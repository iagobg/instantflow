defmodule Instantflow.WorkflowRuntime.ParticipantBoards do
  @moduledoc "Read-only ticket boards over declared participant pages and their pinned audience."
  import Ecto.Query
  alias Instantflow.{Repo, Tenant}
  alias Instantflow.WorkflowCatalog.{ParticipantPages, Retirement, Version}

  alias Instantflow.WorkflowRuntime.{
    AccessFacts,
    BoardActions,
    Projections,
    PublicationWindow,
    Ticket
  }

  @versions 25
  @columns 10
  @cards 10

  def read(actor, workflow_id, key, filters)
      when is_integer(workflow_id) and workflow_id > 0 and is_map(filters) do
    Tenant.read(
      actor,
      fn scope ->
        requested = number(filters["version_id"])
        admitted_page? = fn pin -> Enum.any?(pin.surfaces, &(&1.key == key)) end
        preferred = if requested || filters["version_page"], do: requested, else: admitted_page?

        window =
          Stream.resource(
            fn -> nil end,
            fn
              :done -> {:halt, :done}
              cursor -> eligible(scope, workflow_id, cursor)
            end,
            fn _ -> :ok end
          )
          |> PublicationWindow.select(number(filters["version_page"]) || 1, preferred, @versions)

        selected =
          if filters["version_id"] in [nil, ""],
            do: Enum.find(window.options, admitted_page?),
            else: Enum.find(window.options, &(&1.id == requested && admitted_page?.(&1)))

        board =
          if selected, do: columns(scope, selected.id, key, filters), else: empty()

        %{
          board
          | match: find(scope, workflow_id, key, filters["query"]),
            versions: window.options,
            version_total: window.total,
            version_page: window.page,
            version_pages: pages(window.total, @versions)
        }
      end,
      empty()
    )
  end

  def read(_, _, _, _), do: empty()

  def list(actor, workflow_id, key, filters) do
    Tenant.read(
      actor,
      fn scope ->
        result =
          Projections.participant_search_scoped(
            scope,
            workflow_id,
            key,
            Map.take(filters, ["page"])
          )

        Map.put(result, :match, find(scope, workflow_id, key, filters["query"]))
      end,
      %{match: nil, rows: [], total: 0, page: 1, pages: 1}
    )
  end

  # An exact identifier bounds the search to one ticket and one immutable pin.
  # The returned stage and destination come from a page the participant can open.
  defp find(scope, workflow_id, key, query) do
    number_text =
      if is_binary(query),
        do: query |> String.trim() |> String.replace_prefix("#", ""),
        else: query

    with id when is_integer(id) <- number(number_text),
         %Ticket{} = ticket <- Repo.get_by(Ticket, id: id, workflow_id: workflow_id),
         version = pin(ticket.workflow_version_id),
         page_key when is_binary(page_key) <- surface_for_ticket(scope, version, id, key) do
      page = ParticipantPages.find(version.definition, page_key)
      base = base(scope, version, page["key"])
      status? = page["participant"]["status"]

      preceding =
        if status?, do: where(base, [ticket: t], t.stage == ^ticket.stage), else: base

      count = Repo.aggregate(where(preceding, [ticket: t], t.id > ^id), :count)

      stage =
        if status?, do: Enum.find(version.definition["stages"], &(&1["key"] == ticket.stage))

      %{
        id: id,
        page_key: page["key"],
        label: page["label"],
        version_id: version.id,
        number: version.number,
        stage: stage && stage["key"],
        status: stage && stage["label"],
        card_page: div(count, @cards) + 1
      }
    else
      _ -> nil
    end
  end

  defp surface_for_ticket(scope, version, id, preferred) do
    from([page: p] in Projections.participant_page_query(scope, [version], id),
      order_by: [desc: fragment("?->>'key' = ?", p.value, ^preferred), asc: p.ordinality],
      select: fragment("?->>'key'", p.value),
      limit: 1
    )
    |> Repo.one()
  end

  defp eligible(scope, workflow_id, before) do
    # Select only declarations needed for admission, in bounded keyset batches.
    referenced = from t in Ticket, where: t.workflow_version_id == parent_as(:pin).id

    query =
      from v in Version,
        as: :pin,
        where: v.workflow_id == ^workflow_id,
        where: exists(subquery(referenced)),
        order_by: [desc: v.number],
        limit: @versions

    query = if before, do: where(query, [v], v.number < ^before), else: query

    versions = Repo.all(pin_projection(query, false))

    surfaces =
      Projections.participant_page_query(scope, versions)
      |> order_by([page: p], p.ordinality)
      |> select(
        [discovery_version: v, page: p],
        {v.id, %{key: fragment("?->>'key'", p.value), label: fragment("?->>'label'", p.value)}}
      )
      |> Repo.all()
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    options =
      for pin <- versions,
          admitted = surfaces[pin.id],
          do: %{id: pin.id, number: pin.number, surfaces: admitted}

    cursor = if length(versions) == @versions, do: List.last(versions).number, else: :done
    {options, cursor}
  end

  defp pin(id), do: Repo.one!(pin_projection(from(v in Version, where: v.id == ^id), true))

  defp pin_projection(query, stages?) do
    from v in query,
      select: %Version{
        id: v.id,
        workflow_id: v.workflow_id,
        number: v.number,
        bindings: v.bindings,
        definition:
          fragment(
            """
            jsonb_build_object(
              'sections', (SELECT COALESCE(jsonb_agg(jsonb_build_object('key', s->'key',
                'access', s->'access', 'assignment', s->'assignment')), '[]') FROM jsonb_array_elements(?->'sections') s),
              'capabilities', COALESCE(?->'capabilities','[]'),
              'participants', (SELECT COALESCE(jsonb_agg(jsonb_build_object('key', r->'key')), '[]')
                FROM jsonb_array_elements(COALESCE(?->'participants', '[]')) r),
              'name', CASE WHEN ? THEN ?->'name' ELSE NULL END,
                'stages', CASE WHEN ? THEN ?->'stages' ELSE '[]'::jsonb END,
              'transitions', CASE WHEN ? THEN (SELECT COALESCE(jsonb_agg(jsonb_build_object(
                'key', e->'key', 'from', e->'from', 'to', e->'to', 'kind', e->'kind', 'actors', e->'actors',
                'disallow_requester', COALESCE(e->'disallow_requester','false'), 'finance_sensitive', COALESCE(e->'finance_sensitive','false'))), '[]')
                FROM jsonb_array_elements(?->'transitions') e) ELSE '[]'::jsonb END,
              'interface', jsonb_build_object('pages', (SELECT COALESCE(jsonb_agg(jsonb_build_object(
                'key', p->'key', 'label', p->'label', 'participant', jsonb_build_object(
                'audience', p->'participant'->'audience', 'visibility_roles', p->'participant'->'visibility_roles',
                'actions', p->'participant'->'actions', 'status', p->'participant'->'status'))), '[]')
                FROM jsonb_array_elements(?->'interface'->'pages') p WHERE jsonb_exists(p, 'participant'))))
            """,
            v.definition,
            v.definition,
            v.definition,
            ^stages?,
            v.definition,
            ^stages?,
            v.definition,
            ^stages?,
            v.definition,
            v.definition
          )
      }
  end

  defp columns(scope, version_id, key, filters) do
    pin = pin(version_id)
    page = ParticipantPages.find(pin.definition, key)
    base = base(scope, pin, key)
    # Status releases the current stage of admitted records. Unoccupied stages
    # and private workflow topology cannot be inferred from a participant page.
    stages =
      if page["participant"]["status"] do
        counts =
          Repo.all(from t in base, group_by: t.stage, select: {t.stage, count(t.id)}) |> Map.new()

        for stage <- pin.definition["stages"],
            total = counts[stage["key"]],
            do: %{id: stage["key"], label: stage["label"], total: total}
      else
        [%{id: "records", label: "Meus registros", total: Repo.aggregate(base, :count)}]
      end

    selected =
      if filters["stage"] in [nil, ""] || !page["participant"]["status"],
        do: stages,
        else: Enum.filter(stages, &(&1.id == filters["stage"]))

    column_pages = pages(length(selected), @columns)
    column_page = min(number(filters["columns_page"]) || 1, column_pages)

    columns =
      for stage <- Enum.slice(selected, (column_page - 1) * @columns, @columns) do
        pages = pages(stage.total, @cards)
        page_number = min(number(get_in(filters, ["column_pages", stage.id])) || 1, pages)

        query =
          if page["participant"]["status"],
            do: where(base, [ticket: t], t.stage == ^stage.id),
            else: base

        tickets =
          Repo.all(
            from t in query,
              order_by: [desc: t.id],
              limit: @cards,
              offset: ^((page_number - 1) * @cards)
          )

        Map.merge(stage, %{tickets: tickets, page: page_number, pages: pages})
      end

    archived? = Retirement.retired?(pin.id)

    actions =
      if !archived? && Instantflow.BoardRollout.actions?(),
        do: action_hints(scope, pin, page, columns),
        else: %{}

    columns =
      Enum.map(columns, fn column ->
        column |> Map.delete(:tickets) |> Map.put(:ids, Enum.map(column.tickets, & &1.id))
      end)

    %{
      empty()
      | version: %{id: pin.id, number: pin.number, archived?: archived?},
        actions: actions,
        label: page["label"],
        process_label: pin.definition["name"],
        stages: if(page["participant"]["status"], do: stages, else: []),
        columns: columns,
        column_pages: column_pages,
        column_page: column_page,
        total: Enum.sum(Enum.map(stages, & &1.total)),
        matching: Enum.sum(Enum.map(selected, & &1.total))
    }
  end

  defp action_hints(_scope, _pin, %{"participant" => %{"actions" => []}}, _columns),
    do: %{}

  defp action_hints(scope, pin, page, columns) do
    tickets = Enum.flat_map(columns, & &1.tickets)
    facts = AccessFacts.for_tickets(scope, tickets, pin)

    visible =
      if page["participant"]["status"], do: MapSet.new(columns, & &1.id), else: MapSet.new()

    candidates =
      Map.new(tickets, fn ticket ->
        edges =
          BoardActions.edges(scope, ticket, pin, Map.fetch!(facts, ticket.id))
          |> Enum.filter(&(&1["key"] in page["participant"]["actions"]))

        {ticket.id, edges}
      end)

    for {id, edges} <-
          BoardActions.ordinary_actions(pin, candidates),
        edges != [],
        into: %{} do
      {id,
       %{
         draggable?:
           Instantflow.BoardRollout.drag?() &&
             Enum.any?(edges, &MapSet.member?(visible, &1["to"]))
       }}
    end
  end

  defp base(scope, version, key),
    do: Projections.view_query(scope, [version], {:participant, key})

  defp empty,
    do: %{
      version: nil,
      actions: %{},
      match: nil,
      versions: [],
      version_total: 0,
      version_page: 1,
      version_pages: 1,
      column_page: 1,
      column_pages: 1,
      label: nil,
      process_label: nil,
      columns: [],
      stages: [],
      total: 0,
      matching: 0
    }

  defp pages(count, limit), do: max(1, div(count + limit - 1, limit))
  defp number(value) when is_integer(value) and value > 0, do: value

  defp number(value) when is_binary(value) and byte_size(value) in 1..18 do
    case Integer.parse(value) do
      {n, ""} when n > 0 -> n
      _ -> nil
    end
  end

  defp number(_), do: nil
end
