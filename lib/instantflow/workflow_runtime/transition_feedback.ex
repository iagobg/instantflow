defmodule Instantflow.WorkflowRuntime.TransitionFeedback do
  @moduledoc "Explain a failed decision using only prerequisites released on the caller's current surface."
  import Ecto.Query
  alias Instantflow.{Repo, Tenant}
  alias Instantflow.WorkflowCatalog.{Definition, ParticipantPages, Version}

  alias Instantflow.WorkflowRuntime.{
    AccessFacts,
    ConfiguredQueries,
    Guards,
    History,
    ParticipantPolicy,
    Policy,
    Projections,
    Section,
    Ticket
  }

  alias Instantflow.Enrollment.Document

  def hint(actor, id, edge, error, surface) do
    Tenant.read(actor, fn scope ->
      with %Ticket{} = ticket <- Repo.get(Ticket, id),
           %Version{} = pin <- Repo.get(Version, ticket.workflow_version_id),
           facts = AccessFacts.load([scope], ticket, pin)[scope.id],
           true <- Policy.discover?(scope, ticket, pin, facts),
           %{} = action <- Enum.find(pin.definition["transitions"], &(&1["key"] == edge)),
           true <- Policy.transition?(scope, ticket, pin, action, facts),
           {:ok, mask} <- surface_fields(scope, ticket, pin, action, surface) do
        allowed =
          for section <- pin.definition["sections"],
              Policy.section?(scope, ticket, pin, section, :read, facts),
              edit? <- [Policy.section?(scope, ticket, pin, section, :edit, facts)],
              field <- section["fields"],
              ref = section["key"] <> "." <> field["key"],
              mask == :all or ref in mask,
              into: %{},
              do: {ref, %{label: field["label"], type: field["type"], edit?: edit?}}

        checks =
          case error do
            :required_fields ->
              Enum.map(action["required_fields"], &%{"op" => "present", "field" => &1})

            :attachment_not_ready ->
              for ref <- action["required_fields"],
                  get_in(allowed, [ref, :type]) == "attachment",
                  do: %{"op" => "attachment_ready", "field" => ref}

            :guard_failed ->
              required_checks(action["guard"])

            _ ->
              []
          end

        released =
          for %{"field" => ref} = check <- checks, Map.has_key?(allowed, ref), do: {ref, check}

        values = released_values(id, Enum.map(released, &elem(&1, 0)))

        Enum.find_value(released, fn {ref, check} ->
          remedy(ticket, ref, allowed[ref], values[ref], check)
        end) || visible_delivery(checks, scope, ticket, pin, facts, surface)
      else
        _ -> nil
      end
    end)
  end

  defp surface_fields(scope, _, pin, _, :record) do
    if ParticipantPages.pages(pin.definition) == [] ||
         ParticipantPolicy.staff_workspace?(scope, pin),
       do: {:ok, :all}
  end

  defp surface_fields(scope, ticket, pin, action, {:participant, workflow, key}) do
    page = ParticipantPages.find(pin.definition, key)

    if ticket.workflow_id == workflow && page &&
         ParticipantPolicy.allowed?(scope, ticket, pin, page) &&
         action["key"] in page["participant"]["actions"],
       do: {:ok, page["participant"]["fields"] ++ page["participant"]["documents"]}
  end

  defp surface_fields(scope, ticket, pin, _, {:board, workflow, version, key}) do
    with true <- ticket.workflow_id == workflow and pin.id == version,
         %{} = view <- ConfiguredQueries.view(pin, key),
         true <-
           Repo.exists?(
             from t in Projections.view_query(scope, [pin], key), where: t.id == ^ticket.id
           ) do
      {:ok, view["columns"]}
    end
  end

  # An alternative branch is not a mandatory prerequisite.
  defp required_checks(%{"op" => "all", "args" => children}),
    do: Enum.flat_map(children, &required_checks/1)

  defp required_checks(%{"field" => _} = check), do: [check]

  defp required_checks(%{"op" => op} = check)
       when op in ~w(delivery_succeeded communication_succeeded), do: [check]

  defp required_checks(_), do: []

  defp visible_delivery(checks, scope, ticket, version, facts, surface) do
    Enum.find_value(checks, fn
      %{"op" => "delivery_succeeded", "kind" => kind} when surface == :record ->
        events = History.authorized_query(scope, ticket, version, facts)
        query = History.deliveries_query(events, ticket)

        status =
          Repo.one(
            from m in query,
              where: m.kind == ^kind,
              order_by: [desc: m.id],
              limit: 1,
              select: m.status
          )

        label =
          %{
            "simulate_payment" => "Pagamento simulado",
            "simulate_notification" => "Notificação simulada",
            "create_access" => "Criação de acesso simulada"
          }[kind]

        if label && status in ~w(failed pending ambiguous),
          do: {:delivery, label, status, Policy.retry?(scope, ticket, version, facts)}

      %{"op" => "communication_succeeded", "communication" => key} ->
        visible_message(scope, ticket, version, key, facts, surface)

      _ ->
        nil
    end)
  end

  defp visible_message(scope, ticket, version, key, facts, :record) do
    control =
      Enum.find(
        Instantflow.Delivery.Curated.controls(scope, ticket, version, "", facts),
        &(&1.key == key)
      )

    if control && control.message && control.message.status in ~w(failed pending ambiguous),
      do:
        {:delivery, control.label, control.message.status,
         control.message.retry? || control.message.resolve?}
  end

  defp visible_message(scope, ticket, version, key, _, {:participant, workflow, page_key}) do
    page = ParticipantPages.find(version.definition, page_key)

    if key in (page["participant"]["messages"] || []) do
      case Instantflow.Delivery.Curated.inbox(scope, workflow, %{
             "ticket_id" => ticket.id,
             "keys" => [key]
           }).rows do
        [%{label: label, status: status} | _] when status in ~w(pending failed ambiguous) ->
          {:delivery, label, status, false}

        _ ->
          nil
      end
    end
  end

  defp visible_message(_, _, _, _, _, _), do: nil

  defp released_values(_, []), do: %{}

  defp released_values(id, refs) do
    sections = refs |> Enum.map(&(String.split(&1, ".") |> hd())) |> Enum.uniq()

    rows =
      Repo.all(
        from s in Section,
          where: s.ticket_id == ^id and s.key in ^sections,
          select:
            {s.key,
             fragment(
               """
                 (SELECT COALESCE(jsonb_object_agg(f.key, f.value), '{}'::jsonb)
                  FROM jsonb_each(?) f WHERE (? || '.' || f.key) = ANY(?::text[]))
               """,
               s.values,
               s.key,
               ^refs
             )}
      )

    for {section, values} <- rows,
        {key, value} <- values,
        into: %{},
        do: {section <> "." <> key, value}
  end

  defp remedy(ticket, ref, %{type: "attachment"} = field, key, %{"op" => op})
       when op in ~w(present attachment_ready) do
    # A 'present' guard accepts an attached file regardless of its review status.
    if op != "present" || !Definition.present?(key) do
      [section, name] = String.split(ref, ".")

      doc =
        if is_binary(key),
          do:
            Repo.one(
              from d in Document,
                where:
                  d.ticket_id == ^ticket.id and
                    d.section_key == ^section and d.field_key == ^name and d.object_key == ^key,
                select: %{status: d.status, expires_at: d.expires_at}
            )

      status =
        if doc && DateTime.compare(doc.expires_at, DateTime.utc_now()) == :gt, do: doc.status

      case status do
        "ready" -> nil
        "quarantined" -> {:waiting_document, field.label}
        _ -> {:upload, field.label, field.edit?}
      end
    end
  end

  defp remedy(_, ref, field, value, check) do
    if !Guards.pass?(check, %{ref => value}, %{ref => %{"type" => field.type}}, []) do
      if check["op"] == "present",
        do: {:fill, field.label, field.edit?},
        else: {:review, field.label, field.edit?}
    end
  end
end
