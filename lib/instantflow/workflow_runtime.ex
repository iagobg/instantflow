defmodule Instantflow.WorkflowRuntime do
  @moduledoc "Transactional guarded commands. Lock order: actor user, membership, workflow (create) or ticket, sections, receipt/outbox."
  import Ecto.Query
  alias Instantflow.{Repo, Tenant}
  alias Instantflow.WorkflowCatalog.{Capabilities, Definition, Version, Workflow}

  alias Instantflow.WorkflowRuntime.{
    AccessFacts,
    Event,
    FamilyCorrections,
    Guards,
    Policy,
    Receipt,
    Section,
    Ticket
  }

  alias Instantflow.Delivery.Message

  def command(actor, command, origin \\ :generic)

  def command(actor, command, origin) when is_map(command) do
    with :ok <- command_shape(command) do
      transaction =
        if command["operation"] == "assign",
          do: &Tenant.authorize_change/2,
          else: &Tenant.transaction/2

      result =
        transaction.(actor, fn actor ->
          # Tenant supplies current grants and holds the user/membership locks.
          digest = command_digest(command)

          receipt =
            Repo.get_by(Receipt,
              organization_id: actor.organization_id,
              actor_id: actor.user_id,
              operation: command["operation"],
              key: command["key"]
            )

          if receipt do
            ticket = Repo.get!(Ticket, receipt.ticket_id)
            version = Repo.get!(Version, ticket.workflow_version_id)
            unless command_access?(actor, ticket, version), do: Repo.rollback(:forbidden)

            if command["operation"] == "create" and not Policy.create?(actor, version),
              do: Repo.rollback(:forbidden)

            Instantflow.WorkflowCatalog.Retirement.require_active!(version.id)

            unless receipt.digest == digest, do: Repo.rollback(:idempotency_mismatch)
            receipt.result
          else
            ticket = apply_command(actor, command, origin)
            result = %{"ticket_id" => ticket.id, "revision" => ticket.revision}

            Repo.insert!(%Receipt{
              organization_id: actor.organization_id,
              operation: command["operation"],
              actor_id: actor.user_id,
              key: command["key"],
              digest: digest,
              ticket_id: ticket.id,
              result: result
            })

            result
          end
        end)

      if command["operation"] == "assign" and match?({:ok, _}, result),
        do:
          Phoenix.PubSub.broadcast(
            Instantflow.PubSub,
            "organization:#{actor.organization_id}",
            :permissions_changed
          )

      result
    end
  end

  def command(_, _, _), do: {:error, :invalid_command}

  defp command_digest(command),
    do: :crypto.hash(:sha256, :erlang.term_to_binary(command, [:deterministic]))

  @doc "Resolve an actor's original creation command without creating a case or disclosing an unreadable ID."
  def creation_receipt(actor, %{"operation" => "create"} = command) do
    with :ok <- command_shape(command) do
      Tenant.read(
        actor,
        fn scope ->
          with %Receipt{} = receipt <-
                 Repo.get_by(Receipt,
                   organization_id: scope.organization_id,
                   actor_id: scope.user_id,
                   operation: "create",
                   key: command["key"]
                 ),
               true <- receipt.digest == command_digest(command),
               ticket = Repo.get!(Ticket, receipt.ticket_id),
               version = Repo.get!(Version, ticket.workflow_version_id),
               true <- Policy.create?(scope, version) do
            if command_access?(scope, ticket, version) and
                 Instantflow.WorkflowRuntime.ParticipantPages.route(scope, ticket, version) !=
                   :denied, do: {:ok, ticket.id}, else: :handed_off
          else
            _ -> :unknown
          end
        end,
        :unknown
      )
    else
      _ -> :unknown
    end
  end

  @doc "Check an uncertain board transition without executing it again."
  def board_receipt(actor, ticket_id, key) do
    with {:ok, id} when is_integer(id) and id > 0 and id <= 9_223_372_036_854_775_807 <-
           Ecto.Type.cast(:id, ticket_id),
         {:ok, token} <- Ecto.UUID.cast(key) do
      Tenant.read(
        actor,
        fn scope ->
          with %Receipt{} <-
                 Repo.get_by(Receipt,
                   organization_id: scope.organization_id,
                   actor_id: scope.user_id,
                   ticket_id: id,
                   key: token,
                   operation: "transition"
                 ),
               %Ticket{} = ticket <- Repo.get(Ticket, id),
               %Version{} = version <- Repo.get(Version, ticket.workflow_version_id),
               true <- command_access?(scope, ticket, version) do
            :confirmed
          else
            _ -> :unknown
          end
        end,
        :unknown
      )
    else
      _ -> :unknown
    end
  end

  def get(actor, id, options \\ []),
    do: Tenant.read(actor, &get_scoped(&1, id, options), {:error, :not_found})

  # Private to the enclosing Tenant.read callback; never use a caller's cached scope here.
  defp get_scoped(scope, id, options) do
    with %Ticket{} = ticket <- Repo.get(Ticket, id),
         %Version{} = version <- Repo.get(Version, ticket.workflow_version_id),
         facts <- Map.fetch!(AccessFacts.load([scope], ticket, version), scope.id),
         true <- Policy.discover?(scope, ticket, version, facts) do
      project(scope, ticket, version, options, facts)
    else
      _ -> {:error, :not_found}
    end
  end

  @doc false
  def get_in_context(context, id, options \\ []) do
    scope = Tenant.context_scope!(context)
    {ticket, version} = Instantflow.WorkflowRuntime.RecordRead.fetch!(context, id)

    project(
      scope,
      ticket,
      version,
      options,
      Instantflow.WorkflowRuntime.RecordRead.facts!(context, id)
    )
  end

  defp project(scope, ticket, version, options, facts) do
    sections = Repo.all(from s in Section, where: s.ticket_id == ^ticket.id, order_by: s.key)

    readable =
      Enum.filter(
        version.definition["sections"],
        &Policy.section?(scope, ticket, version, &1, :read, facts)
      )

    keys = Enum.map(readable, & &1["key"])

    readable_fields =
      for section <- readable,
          field <- section["fields"],
          into: MapSet.new(),
          do: section["key"] <> "." <> field["key"]

    pages = Instantflow.WorkflowRuntime.History.pages(scope, ticket, version, options, facts)

    directory =
      Instantflow.Participants.Directory.project(
        scope,
        ticket,
        version,
        sections,
        readable,
        Keyword.get(options, :directory_queries, %{}),
        facts
      )

    projected_definition =
      version.definition
      |> Map.take(~w(name stages transitions))
      |> Map.put(
        "sections",
        Enum.map(readable, &Map.take(&1, ~w(key label classification fields)))
      )
      |> Map.update!("transitions", fn edges ->
        Enum.filter(edges, fn edge ->
          Policy.history?(scope, ticket, version, %{operation: edge["key"]}, facts)
        end)
        |> Enum.map(&Map.take(&1, ~w(key label from to kind)))
      end)

    archived? = Instantflow.WorkflowCatalog.Retirement.retired?(version.id)

    {:ok,
     %{
       authorization: Instantflow.Access.fingerprint(scope),
       archived?: archived?,
       ticket: ticket,
       version: %{version | definition: projected_definition, bindings: %{}},
       sections: Enum.filter(sections, &(&1.key in keys)),
       reference_options: directory.options,
       reference_labels: directory.labels,
       section_definitions:
         Enum.map(readable, &Map.take(&1, ~w(key label classification fields))),
       assignments:
         if(archived?,
           do: [],
           else:
             Instantflow.Collaboration.Assignments.controls(
               scope,
               ticket,
               version,
               Keyword.get(options, :assignment_query, ""),
               facts
             )
         ),
       can_retry: not archived? and Policy.retry?(scope, ticket, version, facts),
       editable:
         Enum.filter(
           readable,
           &(not archived? and Policy.section?(scope, ticket, version, &1, :edit, facts))
         )
         |> Enum.map(& &1["key"]),
       transitions:
         Enum.filter(
           version.definition["transitions"],
           &(not archived? and Policy.transition?(scope, ticket, version, &1, facts))
         )
         |> Enum.map(fn edge ->
           amount = get_in(edge, ["finance", "amount_field"])

           Map.take(edge, ~w(key label require_reason kind))
           |> Map.put("resets_work", not is_nil(edge["reset"]))
           |> Map.put("amount_field", if(MapSet.member?(readable_fields, amount), do: amount))
           |> Map.put(
             "required_fields",
             Enum.filter(edge["required_fields"] || [], &MapSet.member?(readable_fields, &1))
           )
           |> Map.put("family_instruction", FamilyCorrections.requested?(version, edge))
         end),
       calculations: Instantflow.Calculations.statuses(scope, ticket, version, facts),
       events: pages.history.rows,
       history_next_cursor: pages.history.next_cursor,
       deliveries: pages.deliveries.rows,
       deliveries_next_cursor: pages.deliveries.next_cursor
     }}
  end

  defdelegate search(actor, filters \\ %{}), to: Instantflow.WorkflowRuntime.Projections

  def list_topic(scope),
    do: "organization:#{scope.organization_id}:user:#{scope.user_id}:requests"

  defdelegate invalidate_lists(organization_id, ticket_ids),
    to: Instantflow.WorkflowRuntime.Notifications

  defp apply_command(actor, %{"operation" => "create"} = command, origin) do
    workflow =
      Repo.one(
        from w in Workflow,
          where: w.id == ^command["workflow_id"] and w.organization_id == ^actor.organization_id,
          lock: "FOR UPDATE"
      )

    unless workflow, do: Repo.rollback(:not_found)

    version =
      Repo.one(
        from v in Version,
          where: v.workflow_id == ^workflow.id,
          order_by: [desc: v.number],
          limit: 1
      )

    unless version && Policy.create?(actor, version),
      do: Repo.rollback(:forbidden)

    if Map.has_key?(command, "expected_version_id") and
         version.id != command["expected_version_id"],
       do: Repo.rollback(:publication_changed)

    Instantflow.WorkflowCatalog.Retirement.require_active!(version.id)

    if Instantflow.WorkflowCatalog.Workspaces.operational?(version.definition) and
         origin != :operations,
       do: Repo.rollback(:workspace_required)

    entry = Enum.find(version.definition["stages"], & &1["initial"])

    ticket =
      Repo.insert!(%Ticket{
        organization_id: actor.organization_id,
        workflow_id: workflow.id,
        workflow_version_id: version.id,
        requester_id: actor.user_id,
        stage: entry["key"],
        assigned_department_id:
          version.bindings["departments"][version.definition["assignment"]["department_binding"]]
      })

    for s <- version.definition["sections"],
        do:
          Repo.insert!(%Section{
            organization_id: actor.organization_id,
            ticket_id: ticket.id,
            key: s["key"]
          })

    record(ticket, actor, "create", nil, nil, [])
    ticket
  end

  defp apply_command(actor, command, _origin) do
    ticket =
      Repo.one(
        from t in Ticket,
          where: t.id == ^command["ticket_id"] and t.organization_id == ^actor.organization_id,
          lock: "FOR UPDATE"
      )

    unless ticket, do: Repo.rollback(:not_found)
    version = Repo.get!(Version, ticket.workflow_version_id)
    unless command_access?(actor, ticket, version), do: Repo.rollback(:forbidden)
    Instantflow.WorkflowCatalog.Retirement.require_active!(version.id)

    sections =
      Repo.all(
        from s in Section, where: s.ticket_id == ^ticket.id, order_by: s.key, lock: "FOR UPDATE"
      )

    case command["operation"] do
      "save_section" ->
        save_section(actor, ticket, version, sections, command)

      "transition" ->
        transition(actor, ticket, version, sections, command)

      "assign" ->
        {updated, audit_reason} =
          Instantflow.Collaboration.Assignments.apply!(actor, ticket, version, command)

        record(updated, actor, "assign:" <> command["section"], ticket.stage, audit_reason, [])
        updated
    end
  end

  defp save_section(actor, ticket, version, sections, c) do
    section = Enum.find(sections, &(&1.key == c["section"]))
    definition = Enum.find(version.definition["sections"], &(&1["key"] == c["section"]))

    if Instantflow.Calculations.Contract.computed?(version.definition, c["section"]),
      do: Repo.rollback(:forbidden)

    unless section && definition && Policy.section?(actor, ticket, version, definition, :edit),
      do: Repo.rollback(:forbidden)

    unless ticket.stage_revision == c["expected_stage_revision"] and
             section.revision == c["expected_section_revision"],
           do: Repo.rollback(:conflict)

    case Definition.validate_values(definition, c["values"]) do
      :ok -> :ok
      {:error, errors} -> Repo.rollback({:invalid_values, errors})
    end

    if Capabilities.enabled?(version.definition, "finance") do
      hold = Repo.get_by(Instantflow.Finance.Hold, ticket_id: ticket.id)
      sensitive = Enum.any?(definition["fields"], &(&1["type"] == "money"))

      if hold && hold.status in ~w(reserved posted) && sensitive,
        do: Repo.rollback(:renew_finance_review)
    end

    Instantflow.PrivateDocuments.validate_values!(actor, ticket, definition, c["values"])

    Instantflow.Participants.Directory.validate_values!(
      actor,
      ticket,
      version,
      definition,
      c["values"]
    )

    Instantflow.Finance.validate_values!(version, sections, section, c["values"])

    section
    |> Ecto.Changeset.change(values: c["values"], revision: section.revision + 1)
    |> Repo.update!()

    updated = ticket |> Ecto.Changeset.change(revision: ticket.revision + 1) |> Repo.update!()

    if Instantflow.Calculations.Contract.calculations?(version.definition),
      do: Instantflow.Calculations.invalidate!(updated, section.key)

    record(updated, actor, "save:" <> section.key, ticket.stage, nil, [])
    updated
  end

  defp transition(actor, ticket, version, sections, c) do
    transition = Enum.find(version.definition["transitions"], &(&1["key"] == c["transition"]))

    unless transition && Policy.transition?(actor, ticket, version, transition),
      do: Repo.rollback(:forbidden)

    Instantflow.Operations.validate_transition!(ticket, version, transition)

    readable_keys =
      version.definition["sections"]
      |> Enum.filter(&Policy.section?(actor, ticket, version, &1, :read))
      |> Enum.map(& &1["key"])

    revisions =
      sections |> Enum.filter(&(&1.key in readable_keys)) |> Map.new(&{&1.key, &1.revision})

    unless ticket.revision == c["expected_revision"] and revisions == c["section_revisions"],
      do: Repo.rollback(:conflict)

    reason = c["reason"]

    unless is_nil(reason) or (is_binary(reason) and String.length(reason) <= 2000),
      do: Repo.rollback(:invalid_reason)

    if transition["require_reason"] and not Definition.present?(reason),
      do: Repo.rollback(:reason_required)

    family_details = FamilyCorrections.details!(version, transition, c["family_instruction"])

    values =
      for s <- sections, {key, value} <- s.values, into: %{}, do: {s.key <> "." <> key, value}

    Instantflow.Participants.Directory.require_current!(ticket, version, sections)

    Instantflow.PrivateDocuments.require_ready!(
      ticket,
      version,
      values,
      transition["required_fields"]
    )

    values = Instantflow.PrivateDocuments.guard_values(ticket, version, values)

    unless Enum.all?(transition["required_fields"], &Definition.present?(values[&1])),
      do: Repo.rollback(:required_fields)

    deliveries =
      Repo.all(
        from m in Message,
          where: m.ticket_id == ^ticket.id,
          where: m.payload == ^%{},
          distinct: m.kind,
          order_by: [asc: m.kind, desc: m.id]
      )
      |> Enum.filter(&(&1.status == "succeeded"))
      |> Enum.map(& &1.kind)

    deliveries = deliveries ++ Instantflow.Delivery.Curated.successes(ticket, version)

    unless Guards.pass?(
             transition["guard"],
             values,
             Definition.fields(version.definition),
             deliveries
           ),
           do: Repo.rollback(:guard_failed)

    if transition["kind"] == "resubmission" and ticket.return_stage != transition["to"],
      do: Repo.rollback(:invalid_return)

    reset_details = Instantflow.WorkflowRuntime.Corrections.apply!(version, sections, transition)

    Instantflow.Calculations.require!(ticket, sections, transition["requires_calculation"])

    return_stage =
      case transition["kind"] do
        "correction" -> ticket.stage
        "resubmission" -> nil
        _ -> ticket.return_stage
      end

    Instantflow.Finance.effect!(actor, ticket, version, transition["finance"], values, reason)

    updated =
      ticket
      |> Ecto.Changeset.change(
        stage: transition["to"],
        assigned_department_id:
          if(transition["department_binding"],
            do: version.bindings["departments"][transition["department_binding"]],
            else: ticket.assigned_department_id
          ),
        return_stage: return_stage,
        revision: ticket.revision + 1,
        stage_revision: ticket.stage_revision + 1
      )
      |> Repo.update!()

    if Instantflow.Calculations.Contract.calculations?(version.definition),
      do: Instantflow.Calculations.invalidate!(updated)

    Instantflow.Calculations.enqueue!(actor, updated, version, sections, transition)

    record(
      updated,
      actor,
      transition["key"],
      ticket.stage,
      reason,
      transition["actions"],
      Map.merge(reset_details, family_details)
    )

    updated
  end

  @doc false
  def record(ticket, actor, operation, from_stage, reason, actions, details \\ %{}) do
    Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended('outbox:' || $1::text, 0))", [
      to_string(actor.organization_id)
    ])

    queued =
      Repo.aggregate(
        from(m in Message,
          where: m.organization_id == ^actor.organization_id and m.status == "pending"
        ),
        :count
      )

    if queued + length(actions) + 1 >
         Application.get_env(:instantflow, :max_pending_deliveries_per_organization, 1000),
       do: Repo.rollback(:queue_full)

    event =
      Repo.insert!(%Event{
        organization_id: actor.organization_id,
        ticket_id: ticket.id,
        actor_id: actor.user_id,
        operation: operation,
        from_stage: from_stage,
        to_stage: ticket.stage,
        reason: reason,
        revision: ticket.revision,
        details: details
      })

    for {action, index} <-
          Enum.with_index([%{"type" => "refresh", "behavior" => "success"} | actions]) do
      Repo.insert!(%Message{
        organization_id: actor.organization_id,
        ticket_id: ticket.id,
        event_id: event.id,
        key: "event:#{event.id}:#{index}",
        kind: action["type"],
        behavior: action["behavior"]
      })
    end

    event
  end

  defp command_access?(actor, ticket, version) do
    Policy.discover?(actor, ticket, version)
  end

  defp command_shape(c) do
    allowed =
      case c["operation"] do
        "create" ->
          ~w(operation key workflow_id expected_version_id)

        "save_section" ->
          ~w(operation key ticket_id section values expected_stage_revision expected_section_revision)

        "transition" ->
          ~w(operation key ticket_id transition expected_revision section_revisions reason family_instruction)

        "assign" ->
          ~w(operation key ticket_id section membership_id expected_revision reason)

        _ ->
          []
      end

    required = allowed -- ["reason", "expected_version_id", "family_instruction"]

    valid =
      allowed != [] and Enum.all?(Map.keys(c), &(&1 in allowed)) and
        Enum.all?(required, &Map.has_key?(c, &1)) and
        (c["operation"] != "assign" or is_nil(c["membership_id"]) or
           (is_integer(c["membership_id"]) and c["membership_id"] > 0)) and
        is_binary(c["key"]) and byte_size(c["key"]) in 1..128 and
        Enum.all?(
          Enum.filter(
            Map.keys(c),
            &(&1 in ~w(workflow_id ticket_id expected_version_id expected_stage_revision expected_section_revision expected_revision))
          ),
          &(is_integer(c[&1]) and c[&1] > 0 and c[&1] < 9_223_372_036_854_775_807)
        )

    if valid, do: :ok, else: {:error, :invalid_command}
  end
end
