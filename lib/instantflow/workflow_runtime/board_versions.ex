defmodule Instantflow.WorkflowRuntime.BoardVersions do
  @moduledoc false
  import Ecto.Query
  alias Instantflow.{Repo, Tenant}
  alias Instantflow.WorkflowCatalog.{Version, Workspaces}
  alias Instantflow.WorkflowRuntime.{ConfiguredQueries, Projections, PublicationWindow, Ticket}

  @batch_size 25
  # Hyphens are outside the alphabet for published declaration keys.
  @default_key "process-board"
  @derived_prefix "derived-"
  @record_types ~w(table calendar assignments)

  def default_key, do: @default_key
  def board_key(key, "board"), do: key
  def board_key(key, type) when type in @record_types, do: @derived_prefix <> key

  defp source_key(@derived_prefix <> key), do: key
  defp source_key(key), do: key

  # Caller holds Tenant's fresh authorization gate. Only the selected publication
  # is subsequently loaded in full. Historical discovery transfers read-policy
  # declarations in keyset batches, never fields, stages or transition bodies.
  def page(scope, workflow_id, key, requested_page, pin, limit) do
    latest_id = current_workspace_id(scope, workflow_id)

    options(scope, workflow_id, key, latest_id)
    |> PublicationWindow.select(requested_page, pin, limit)
    |> Map.put(:latest_id, latest_id)
  end

  def available?(actor, workflow_id) do
    Tenant.read(
      actor,
      fn scope ->
        options(scope, workflow_id, @default_key, current_workspace_id(scope, workflow_id))
        |> Enum.any?()
      end,
      false
    )
  end

  defp options(scope, workflow_id, key, latest_id) do
    Stream.resource(
      fn -> nil end,
      fn
        :done ->
          {:halt, :done}

        before_number ->
          batch = candidates(workflow_id, key, latest_id, before_number)
          cursor = if length(batch) == @batch_size, do: List.last(batch).number, else: :done
          {eligible_options(scope, key, batch, latest_id), cursor}
      end,
      fn _ -> :ok end
    )
  end

  # The stage diagram follows the same admission rules, restricted to its exact pin.
  def get(scope, workflow_id, key, version_id) when is_integer(version_id) and version_id > 0 do
    latest_id = current_workspace_id(scope, workflow_id)
    versions = candidates(workflow_id, key, latest_id, nil, version_id)

    if eligible_options(scope, key, versions, latest_id) != [], do: Repo.get!(Version, version_id)
  end

  defp current_workspace_id(scope, workflow_id) do
    Repo.one(
      from v in Workspaces.authorized_query(scope, :workspace),
        where: v.workflow_id == ^workflow_id,
        select: v.id
    )
  end

  defp eligible_options(_scope, _key, [], _latest_id), do: []

  defp eligible_options(scope, @default_key, versions, latest_id) do
    sources =
      versions
      |> Enum.flat_map(& &1.definition["views"])
      |> Enum.map(&board_key(&1["key"], &1["type"]))
      |> Enum.uniq()

    case sources do
      [] -> []
      [only] -> eligible_options(scope, only, versions, latest_id)
      _ -> preferred_options(scope, versions, latest_id)
    end
  end

  defp eligible_options(scope, key, versions, latest_id) do
    source = source_key(key)

    visible =
      Enum.filter(versions, fn version ->
        view = ConfiguredQueries.view(version, source)

        view && board_key(source, view["type"]) == key &&
          Projections.visible_view?(scope, version, view)
      end)

    admitted =
      scope
      |> Projections.view_query(visible, source)
      |> distinct([ticket: t], t.workflow_version_id)
      |> select([ticket: t], t.workflow_version_id)
      |> Repo.all()
      |> MapSet.new()

    for version <- visible,
        version.id == latest_id or MapSet.member?(admitted, version.id),
        do: %{id: version.id, number: version.number, source_key: source}
  end

  defp preferred_options(scope, versions, latest_id) do
    # Pick one source per publication, preferring an authored board that
    # actually admits a row over empty or inaccessible declarations.
    admitted =
      Repo.all(
        from [discovery_version: v, declared_view: w] in Projections.admitted_views(
               scope,
               versions
             ),
             distinct: v.id,
             order_by: [
               asc: v.id,
               desc: fragment("?->>'type' = 'board'", w.value),
               asc: fragment("?::int", w.ordinality)
             ],
             select: {v.id, fragment("?->>'key'", w.value)}
      )
      |> Map.new()

    for version <- versions,
        key = admitted[version.id] || (version.id == latest_id && empty_source(scope, version)),
        key,
        do: %{id: version.id, number: version.number, source_key: key}
  end

  defp empty_source(scope, version) do
    version.definition["views"]
    |> Enum.filter(&Projections.visible_view?(scope, version, &1))
    |> Enum.sort_by(&(&1["type"] != "board"))
    |> List.first()
    |> case do
      nil -> nil
      view -> view["key"]
    end
  end

  @doc false
  def candidates(workflow_id, key, latest_id, before_number, version_id \\ nil) do
    source = source_key(key)
    all_views? = key == @default_key

    populated =
      from t in Ticket,
        where:
          t.workflow_version_id == parent_as(:version).id and
            t.organization_id == parent_as(:version).organization_id

    query =
      from v in Version,
        as: :version,
        where: v.workflow_id == ^workflow_id,
        where: v.id == ^(latest_id || 0) or exists(subquery(populated)),
        order_by: [desc: v.number],
        limit: @batch_size

    query = if before_number, do: where(query, [v], v.number < ^before_number), else: query
    query = if version_id, do: where(query, [v], v.id == ^version_id), else: query

    Repo.all(
      from v in query,
        select: %Version{
          id: v.id,
          number: v.number,
          organization_id: v.organization_id,
          workflow_id: v.workflow_id,
          bindings: v.bindings,
          definition:
            fragment(
              """
              jsonb_build_object(
                'creation', jsonb_build_object('roles', ?->'creation'->'roles'),
                'interface', jsonb_build_object(
                  'access', ?->'interface'->'access',
                  'pages', CASE WHEN jsonb_path_exists(?, '$.interface.pages[*].participant')
                    THEN '[{"participant":{}}]'::jsonb ELSE '[]'::jsonb END),
                'participants', (SELECT COALESCE(jsonb_agg(jsonb_build_object('key', p->'key')), '[]'::jsonb)
                  FROM jsonb_array_elements(COALESCE(?->'participants', '[]'::jsonb)) p),
                'sections', (SELECT COALESCE(jsonb_agg(jsonb_build_object(
                  'key', s->'key', 'access', s->'access', 'assignment', s->'assignment')), '[]'::jsonb)
                  FROM jsonb_array_elements(?->'sections') s),
                'views', (SELECT COALESCE(jsonb_agg(jsonb_build_object(
                  'key', w.value->'key', 'type', w.value->'type', 'columns', w.value->'columns',
                  'visibility_roles', w.value->'visibility_roles') ORDER BY w.position), '[]'::jsonb)
                  FROM jsonb_array_elements(?->'views') WITH ORDINALITY w(value, position) WHERE ? OR w.value->>'key' = ?))
              """,
              v.definition,
              v.definition,
              v.definition,
              v.definition,
              v.definition,
              v.definition,
              ^all_views?,
              ^source
            )
        }
    )
  end
end
