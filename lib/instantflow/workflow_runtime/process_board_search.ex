defmodule Instantflow.WorkflowRuntime.ProcessBoardSearch do
  @moduledoc """
  Search the configured record surfaces of one process across populated publications.
  Results are newest publication first, then newest ticket. Counts and page boundaries
  operate on distinct authorized tickets, even if several surfaces admit the same case.
  """
  import Ecto.Query
  alias Instantflow.{Repo, Tenant}
  alias Instantflow.WorkflowCatalog.{Definition, Version}

  alias Instantflow.WorkflowRuntime.{
    BoardVersions,
    ConfiguredQueries,
    PolicyQuery,
    Projections,
    StageBoards,
    Ticket
  }

  @page_size 25
  @version_batch 12
  @empty %{rows: [], total: 0, page: 1, pages: 1}

  def search(actor, workflow_id, %{"query" => query} = params)
      when is_integer(workflow_id) and workflow_id > 0 and is_binary(query) do
    term = query |> String.slice(0, 100) |> String.trim()

    if term == "" do
      @empty
    else
      Tenant.read(
        actor,
        fn scope ->
          batches = count_batches(scope, workflow_id, term, nil, [])
          total = Enum.sum(Enum.map(batches, & &1.count))
          pages = max(1, div(total + @page_size - 1, @page_size))
          page = min(positive(params["page"]) || 1, pages)

          rows = page_rows(batches, scope, workflow_id, term, (page - 1) * @page_size, @page_size)
          %{rows: rows, page: page, pages: pages, total: total}
        end,
        @empty
      )
    end
  end

  def search(_, _, _), do: @empty

  def locate(actor, workflow_id, ticket_id, view_key \\ nil)

  def locate(actor, workflow_id, ticket_id, view_key)
      when is_integer(workflow_id) and workflow_id > 0 do
    with id when not is_nil(id) <- positive(ticket_id) do
      Tenant.read(
        actor,
        fn scope ->
          version =
            Repo.one(
              from t in Ticket,
                join: v in Version,
                on: v.id == t.workflow_version_id,
                where:
                  t.id == ^id and t.workflow_id == ^workflow_id and
                    t.organization_id == ^scope.organization_id,
                select: v
            )

          if version do
            scope
            |> surfaces(version)
            |> Enum.filter(&(is_nil(view_key) || board_key(&1) == view_key))
            |> Enum.find_value({:error, :not_found}, fn view ->
              position(scope, version, view, id)
            end)
          else
            {:error, :not_found}
          end
        end,
        {:error, :not_found}
      )
    else
      _ -> {:error, :not_found}
    end
  end

  def locate(_, _, _, _), do: {:error, :not_found}

  defp position(scope, version, view, id) do
    key = view["key"]
    order = ConfiguredQueries.order_terms(scope, [version], key, [version.id])
    ticket_stage = from t in Ticket, where: t.id == ^id, select: t.stage

    ranked =
      scope
      |> Projections.view_query([version], key)
      |> where([ticket: t], t.stage == subquery(ticket_stage))
      |> windows(card_order: [order_by: ^order])
      |> select([ticket: t], %{
        id: t.id,
        stage: t.stage,
        position: over(row_number(), :card_order)
      })

    case Repo.one(from r in subquery(ranked), where: r.id == ^id) do
      nil ->
        nil

      row ->
        {:ok,
         %{
           view: board_key(view),
           version_id: version.id,
           stage: row.stage,
           card_page: div(row.position - 1, StageBoards.card_limit()) + 1
         }}
    end
  end

  defp count_batches(scope, workflow_id, term, before, acc) do
    query = versions_query(scope, workflow_id, term)
    query = if before, do: where(query, [v], v.number < ^before), else: query
    versions = Repo.all(limit(query, @version_batch))

    count =
      case matches(scope, versions, term) do
        nil -> 0
        query -> Repo.aggregate(query, :count)
      end

    acc = if count > 0, do: [%{ids: Enum.map(versions, & &1.id), count: count} | acc], else: acc

    if length(versions) == @version_batch do
      count_batches(scope, workflow_id, term, List.last(versions).number, acc)
    else
      Enum.reverse(acc)
    end
  end

  # Retain counts and a bounded set of publication IDs per batch. Only fetch
  # ticket rows from the SQL windows that intersect the clamped results page.
  defp page_rows([], _, _, _, _, _), do: []
  defp page_rows(_, _, _, _, _, 0), do: []

  defp page_rows([%{count: count} | rest], scope, workflow_id, term, skip, remaining)
       when skip >= count,
       do: page_rows(rest, scope, workflow_id, term, skip - count, remaining)

  defp page_rows([batch | rest], scope, workflow_id, term, skip, remaining) do
    versions =
      versions_query(scope, workflow_id, term) |> where([v], v.id in ^batch.ids) |> Repo.all()

    by_id = Map.new(versions, &{&1.id, &1})
    amount = min(batch.count - skip, remaining)

    rows =
      case matches(scope, versions, term) do
        nil ->
          []

        matched ->
          Repo.all(
            from r in subquery(matched),
              join: v in Version,
              on: v.id == r.version_id,
              order_by: [desc: v.number, desc: r.id],
              limit: ^amount,
              offset: ^skip
          )
      end
      |> Enum.map(fn row ->
        version = Map.fetch!(by_id, row.version_id)
        stage = Enum.find(version.definition["stages"], &(&1["key"] == row.stage))

        row
        |> Map.delete(:priority)
        |> Map.merge(%{version_number: version.number, stage_label: stage["label"]})
      end)

    rows ++ page_rows(rest, scope, workflow_id, term, 0, remaining - length(rows))
  end

  defp versions_query(scope, workflow_id, term) do
    populated = from t in Ticket, where: t.workflow_version_id == parent_as(:pin).id

    # A ticket number identifies one pin. Limit the publication scan before
    # applying the same per-surface admission and field rules as text search.
    populated =
      case exact_id(term) do
        nil -> populated
        id -> where(populated, [t], t.id == ^id)
      end

    from v in Version,
      as: :pin,
      where: v.organization_id == ^scope.organization_id and v.workflow_id == ^workflow_id,
      where: exists(subquery(populated)),
      order_by: [desc: v.number],
      select: %Version{
        id: v.id,
        number: v.number,
        workflow_id: v.workflow_id,
        organization_id: v.organization_id,
        bindings: v.bindings,
        definition:
          fragment(
            """
            jsonb_build_object(
              'creation', jsonb_build_object('roles', ?->'creation'->'roles'),
              'interface', jsonb_build_object('access', ?->'interface'->'access',
                'pages', CASE WHEN jsonb_path_exists(?, '$.interface.pages[*].participant')
                  THEN '[{"participant":{}}]'::jsonb ELSE '[]'::jsonb END),
              'participants', (SELECT COALESCE(jsonb_agg(jsonb_build_object('key', p->'key')), '[]'::jsonb)
                FROM jsonb_array_elements(COALESCE(?->'participants','[]'::jsonb)) p),
              'sections', (SELECT jsonb_agg(jsonb_build_object('key', s->'key', 'access', s->'access',
                'assignment', s->'assignment', 'fields',
                (SELECT COALESCE(jsonb_agg(jsonb_build_object('key', f->'key', 'type', f->'type')), '[]'::jsonb)
                 FROM jsonb_array_elements(s->'fields') f))) FROM jsonb_array_elements(?->'sections') s),
              'views', ?->'views', 'stages', ?->'stages')
            """,
            v.definition,
            v.definition,
            v.definition,
            v.definition,
            v.definition,
            v.definition,
            v.definition
          )
      }
  end

  defp surfaces(scope, version) do
    version.definition["views"]
    |> Enum.filter(&Projections.visible_view?(scope, version, &1))
    |> Enum.sort_by(&(&1["type"] != "board"))
  end

  defp board_key(view), do: BoardVersions.board_key(view["key"], view["type"])

  defp matches(scope, versions, term) do
    queries =
      for [version | _] = pins <- PolicyQuery.groups(versions),
          {view, priority} <- Enum.with_index(surfaces(scope, version)) do
        fields = Definition.fields(version.definition)

        text_refs =
          Enum.filter(view["columns"], &(fields[&1]["type"] in ~w(short_text long_text)))

        id = positive(String.replace_prefix(term, "#", ""))
        id_match = dynamic([ticket: t], t.id == ^(id || 0))
        fallback = dynamic([ticket: t], fragment("'Registro #' || ?::text", t.id))

        {predicate, title} =
          Enum.reduce(Enum.reverse(text_refs), {id_match, fallback}, fn ref, {match, title} ->
            value = ConfiguredQueries.field_value(scope, version, ref)
            text = dynamic(fragment("(? #>> '{}')", ^value))

            {dynamic(^match or fragment("strpos(lower(?), lower(?::text)) > 0", ^text, ^term)),
             dynamic(fragment("COALESCE(NULLIF(BTRIM(?), ''), ?)", ^text, ^title))}
          end)

        predicate = if exact_id(term), do: id_match, else: predicate
        preview = dynamic(fragment("left(?, 80)", ^title))

        scope
        |> Projections.view_query(pins, view["key"])
        |> where(^predicate)
        |> select([ticket: t], %{
          id: t.id,
          version_id: t.workflow_version_id,
          stage: t.stage,
          view: type(^board_key(view), :string),
          priority: type(^priority, :integer)
        })
        |> select_merge(^%{title: preview})
      end

    case queries do
      [] ->
        nil

      [first | rest] ->
        union = Enum.reduce(rest, first, fn query, acc -> union_all(acc, ^query) end)
        from r in subquery(union), distinct: r.id, order_by: [r.id, r.priority]
    end
  end

  defp exact_id("#" <> digits), do: positive(digits)
  defp exact_id(_term), do: nil

  defp positive(value) when is_binary(value) and byte_size(value) <= 19 do
    if String.match?(value, ~r/\A[0-9]+\z/), do: positive(String.to_integer(value))
  end

  defp positive(value) when is_integer(value) and value in 1..9_223_372_036_854_775_807, do: value
  defp positive(_), do: nil
end
