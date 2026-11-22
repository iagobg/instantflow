defmodule Instantflow.WorkflowRuntime.StageBoards do
  @moduledoc "Version-separated stage boards over the shared authorized record projection."
  import Ecto.Query
  alias Instantflow.{Repo, Tenant}
  alias Instantflow.WorkflowCatalog.{Retirement, Version}
  alias Instantflow.WorkflowRuntime.{BoardActions, BoardVersions, ConfiguredQueries, Projections}

  @card_limit 10
  @column_limit 10
  @version_limit 25

  def card_limit, do: @card_limit

  def read(actor, workflow_id, key, filters)
      when is_integer(workflow_id) and workflow_id > 0 and is_binary(key) and is_map(filters) do
    Tenant.read(actor, fn scope -> read_scoped(scope, workflow_id, key, filters) end, empty())
  end

  def read(_, _, _, _), do: empty()

  defp read_scoped(scope, workflow_id, key, filters) do
    pin = positive(filters["version_id"], 0)

    %{options: options, page: page, total: total, latest_id: latest_id} =
      BoardVersions.page(
        scope,
        workflow_id,
        key,
        positive(filters["version_page"], 1),
        pin,
        @version_limit
      )

    selected =
      if filters["version_id"] in [nil, ""],
        do: List.first(options),
        else: Enum.find(options, &(&1.id == pin))

    navigation = %{
      version_options: Enum.map(options, &Map.take(&1, [:id, :number])),
      version_page: page,
      version_pages: max(1, ceil(total / @version_limit)),
      version_total: total
    }

    if selected do
      version = Repo.get!(Version, selected.id)
      source = ConfiguredQueries.view(version, selected.source_key)
      base = Projections.view_query(scope, [version], selected.source_key)

      board(scope, selected.source_key, filters, version, latest_id, base)
      |> Map.put(:source, %{key: selected.source_key, type: source["type"]})
      |> Map.merge(navigation)
    else
      empty() |> Map.merge(navigation)
    end
  end

  defp board(scope, key, filters, version, latest_id, base) do
    base = where(base, [ticket: t], t.workflow_version_id == ^version.id)
    # Count every stage for the navigator under the same authorized search.
    # The selected stage restricts the columns and their per-stage SQL reads.
    filtered = Projections.filter_query(base, scope, [version], key, Map.delete(filters, "stage"))

    counts =
      Repo.all(from t in filtered, group_by: t.stage, select: {t.stage, count(t.id)}) |> Map.new()

    stages = version.definition["stages"]
    stage = filters["stage"]

    displayed_stages =
      if is_binary(stage) and stage != "",
        do: Enum.filter(stages, &(&1["key"] == stage)),
        else: stages

    column_pages = max(1, ceil(length(displayed_stages) / @column_limit))
    column_page = min(positive(filters["columns_page"], 1), column_pages)
    stage_pages = if is_map(filters["column_pages"]), do: filters["column_pages"], else: %{}

    columns =
      displayed_stages
      |> Enum.slice((column_page - 1) * @column_limit, @column_limit)
      |> Enum.map(fn stage ->
        count = Map.get(counts, stage["key"], 0)
        pages = max(1, ceil(count / @card_limit))

        %{
          id: stage["key"],
          label: stage["label"],
          initial?: stage["initial"],
          terminal?: stage["terminal"],
          total: count,
          pages: pages,
          page: min(positive(stage_pages[stage["key"]], 1), pages)
        }
      end)

    tickets =
      Enum.flat_map(columns, fn column ->
        if column.total == 0 do
          []
        else
          filtered
          |> where([ticket: t], t.stage == ^column.id)
          |> ConfiguredQueries.order(scope, [version], key, [version.id])
          |> limit(@card_limit)
          |> offset(^((column.page - 1) * @card_limit))
          |> Repo.all()
        end
      end)

    metadata = ConfiguredQueries.metadata(base, scope, [version], key)

    projected =
      Projections.project(
        scope,
        %{
          tickets: tickets,
          versions: %{version.id => version},
          filtered: Enum.sum(Enum.map(displayed_stages, &Map.get(counts, &1["key"], 0))),
          counts: counts,
          stage_labels: Map.new(stages, &{&1["key"], &1["label"]}),
          page: 1,
          pages: 1,
          query_metadata: metadata
        },
        key
      )

    archived? = Retirement.retired?(version.id)

    actions =
      if !archived? && Instantflow.BoardRollout.actions?(),
        do: BoardActions.card_actions(scope, tickets, version),
        else: %{}

    rows =
      Enum.map(projected.rows, fn row ->
        kind = actions[row.id]

        Map.merge(row, %{
          actionable?: kind != nil,
          draggable?: kind == :transition && Instantflow.BoardRollout.drag?()
        })
      end)

    columns =
      Enum.map(columns, fn column ->
        Map.put(column, :rows, Enum.filter(rows, &(&1.stage == column.id)))
      end)

    Map.merge(projected, %{
      available?: true,
      rows: rows,
      version: %{
        id: version.id,
        number: version.number,
        current?: latest_id == version.id,
        archived?: archived?
      },
      columns: columns,
      stages:
        Enum.map(
          stages,
          &%{id: &1["key"], label: &1["label"], count: Map.get(counts, &1["key"], 0)}
        ),
      columns_page: column_page,
      columns_pages: column_pages,
      stage_total: length(stages),
      loaded: length(tickets),
      card_limit: @card_limit
    })
  end

  defp positive(value, default) when is_binary(value) and byte_size(value) <= 18 do
    case Integer.parse(value) do
      {number, ""} when number > 0 -> min(number, 1_000_000_000)
      _ -> default
    end
  end

  defp positive(value, _) when is_integer(value) and value > 0, do: min(value, 1_000_000_000)
  defp positive(_, default), do: default

  def empty do
    %{
      available?: false,
      source: nil,
      version: nil,
      version_options: [],
      version_page: 1,
      version_pages: 1,
      version_total: 0,
      columns: [],
      stages: [],
      rows: [],
      total: 0,
      loaded: 0,
      columns_page: 1,
      columns_pages: 1,
      stage_total: 0,
      card_limit: @card_limit,
      filters: [],
      urgent: 0,
      assignment?: false
    }
  end
end
