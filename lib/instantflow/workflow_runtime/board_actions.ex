defmodule Instantflow.WorkflowRuntime.BoardActions do
  @moduledoc "Review a single card and submit its observed revisions through the workflow owner."
  import Ecto.Query
  alias Instantflow.{Operations, Repo, Tenant, WorkflowRuntime}
  alias Instantflow.WorkflowCatalog.{Definition, Retirement, Version, Workspaces}

  alias Instantflow.WorkflowRuntime.{
    AccessFacts,
    ConfiguredQueries,
    Policy,
    Projections,
    Receipt,
    Section
  }

  def edges(scope, ticket, version, facts) do
    Enum.filter(version.definition["transitions"], fn edge ->
      Policy.transition?(scope, ticket, version, edge, facts) &&
        (edge["kind"] != "resubmission" || ticket.return_stage == edge["to"])
    end)
  end

  def card_actions(scope, tickets, version) do
    facts = AccessFacts.for_tickets(scope, tickets, version)
    candidates = Map.new(tickets, &{&1.id, edges(scope, &1, version, facts[&1.id])})
    page = settlement_page(scope, version)

    Map.new(partition_actions(version, candidates), fn {id, {ordinary, session}} ->
      kind =
        cond do
          ordinary != [] -> :transition
          session && page -> :handoff
          true -> nil
        end

      {id, kind}
    end)
  end

  def ordinary_actions(version, candidates) do
    Map.new(partition_actions(version, candidates), fn {id, {ordinary, _}} -> {id, ordinary} end)
  end

  # One bounded session lookup covers both declared service processes and
  # historical sessions whose published definition predates that declaration.
  defp partition_actions(version, candidates) do
    terminal = MapSet.new(for s <- version.definition["stages"], s["terminal"], do: s["key"])
    closing? = &MapSet.member?(terminal, &1["to"])
    ids = for {id, edges} <- candidates, Enum.any?(edges, closing?), do: id

    sessions =
      if ids == [] do
        %{}
      else
        Map.new(
          Repo.all(
            from s in Operations.Session, where: s.ticket_id in ^ids, select: {s.ticket_id, s.id}
          )
        )
      end

    service? = Workspaces.operational?(version.definition)
    close_key = Workspaces.close_transition(version.definition)

    Map.new(candidates, fn {id, edges} ->
      session = sessions[id]

      if service? || session do
        ordinary = Enum.reject(edges, closing?)
        handoff = if Enum.any?(edges, &(&1["key"] == close_key)), do: session
        {id, {ordinary, handoff}}
      else
        {id, {edges, nil}}
      end
    end)
  end

  defp settlement_page(scope, version) do
    if Workspaces.allowed?(scope, version, "view") &&
         Workspaces.allowed?(scope, version, "operate") do
      Enum.find(Workspaces.pages(version.definition), &("settlement" in &1["blocks"]))
    end
  end

  def review(actor, workflow_id, pin, source, id) do
    Tenant.read(
      actor,
      fn scope ->
        with {:ok, ticket, version} <- admitted(scope, workflow_id, pin, source, id, :read),
             false <- Retirement.retired?(version.id) do
          facts = Map.fetch!(AccessFacts.load([scope], ticket, version), scope.id)

          readable =
            for section <- version.definition["sections"],
                Policy.section?(scope, ticket, version, section, :read, facts),
                do: section["key"]

          sections =
            Repo.all(from s in Section, where: s.ticket_id == ^ticket.id and s.key in ^readable)

          stage_labels = Map.new(version.definition["stages"], &{&1["key"], &1["label"]})
          eligible = edges(scope, ticket, version, facts)
          {decisions, session} = Map.fetch!(partition_actions(version, %{id => eligible}), id)
          page = if session, do: settlement_page(scope, version)
          handoff = if page, do: %{id: session, page: page["key"]}

          {:ok,
           %{
             id: ticket.id,
             workflow_id: workflow_id,
             pin: pin,
             source: source,
             revision: ticket.revision,
             stage_revision: ticket.stage_revision,
             stage: ticket.stage,
             stage_label: stage_labels[ticket.stage],
             section_revisions: Map.new(sections, &{&1.key, &1.revision}),
             fields: review_fields(scope, version, source, sections),
             actions:
               Enum.map(decisions, fn edge ->
                 %{
                   id: edge["key"],
                   label: edge["label"],
                   stage: edge["to"],
                   destination: stage_labels[edge["to"]],
                   require_reason: edge["require_reason"] == true
                 }
               end),
             handoff: handoff
           }}
        else
          true -> {:error, :retired_version}
          error -> error
        end
      end,
      {:error, :forbidden}
    )
  end

  def confirm(actor, reviewed, edge_id, reason, key) do
    Tenant.transaction(actor, fn scope ->
      with {:ok, ticket, version} <-
             admitted(
               scope,
               reviewed.workflow_id,
               reviewed.pin,
               reviewed.source,
               reviewed.id,
               :write
             ),
           true <- Enum.any?(reviewed.actions, &(&1.id == edge_id)) do
        # A repeat of an already committed command is resolved by the owner's
        # receipt (including payload digest), even after its stage has moved.
        if ticket.stage_revision != reviewed.stage_revision ||
             ticket.revision != reviewed.revision do
          unless Repo.exists?(
                   from r in Receipt,
                     where:
                       r.actor_id == ^scope.user_id and r.ticket_id == ^ticket.id and
                         r.operation == "transition" and r.key == ^key
                 ),
                 do: Repo.rollback(:conflict)
        else
          edge = Enum.find(version.definition["transitions"], &(&1["key"] == edge_id))
          # The service owner can have claimed a legacy record since review.
          # Recheck that boundary with the ticket locked even if revisions match.
          unless edge && ordinary_actions(version, %{ticket.id => [edge]})[ticket.id] != [],
            do: Repo.rollback(:forbidden)
        end

        command = %{
          "operation" => "transition",
          "ticket_id" => reviewed.id,
          "key" => key,
          "transition" => edge_id,
          "reason" => reason,
          "expected_revision" => reviewed.revision,
          "section_revisions" => reviewed.section_revisions
        }

        case WorkflowRuntime.command(scope, command) do
          {:ok, result} -> result
          {:error, error} -> Repo.rollback(error)
        end
      else
        _ -> Repo.rollback(:forbidden)
      end
    end)
  end

  def receipt(actor, workflow_id, pin, source, id, key) do
    Tenant.read(
      actor,
      fn scope ->
        case admitted(scope, workflow_id, pin, source, id, :read) do
          {:ok, _, _} -> WorkflowRuntime.board_receipt(scope, id, key)
          _ -> :unknown
        end
      end,
      :unknown
    )
  end

  defp admitted(scope, workflow_id, pin, source, id, lock) do
    with %Version{workflow_id: ^workflow_id} = version <- Repo.get(Version, pin),
         %{} <- ConfiguredQueries.view(version, source) do
      query =
        from t in Projections.view_query(scope, [version], source),
          where: t.id == ^id and t.workflow_id == ^workflow_id and t.workflow_version_id == ^pin

      query = if lock == :write, do: lock(query, "FOR UPDATE"), else: Tenant.lock_for_read(query)

      case Repo.one(query) do
        nil -> {:error, :forbidden}
        ticket -> {:ok, ticket, version}
      end
    else
      _ -> {:error, :forbidden}
    end
  end

  defp review_fields(scope, version, source, sections) do
    values = Map.new(sections, &{&1.key, &1.values})
    fields = Definition.fields(version.definition)

    cells =
      for ref <- ConfiguredQueries.view(version, source)["columns"],
          field = fields[ref],
          [section, key] = String.split(ref, "."),
          Map.has_key?(values, section),
          do: {field, values[section][key]}

    instants = for {%{"type" => "datetime"}, value} <- cells, is_binary(value), do: value
    formatted = Instantflow.LocalTime.format_many(instants, scope.organization.timezone)

    Enum.map(cells, fn {field, value} ->
      %{label: field["label"], value: display(field["type"], value, formatted)}
    end)
  end

  defp display(_, value, _) when value in [nil, "", []], do: "Não informado"
  defp display("datetime", value, formatted), do: Map.get(formatted, value, value)

  defp display(type, _, _) when type in ~w(attachment directory_reference),
    do: "Consulte no registro"

  defp display("money", value, _) when is_integer(value), do: Operations.money(value)
  defp display(_, true, _), do: "Sim"
  defp display(_, false, _), do: "Não"
  defp display(_, values, _) when is_list(values), do: Enum.join(values, ", ")
  defp display(_, value, _), do: to_string(value)
end
