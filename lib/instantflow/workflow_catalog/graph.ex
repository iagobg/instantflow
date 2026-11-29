defmodule Instantflow.WorkflowCatalog.Graph do
  @moduledoc "Deterministic stage layout with a forward path and labeled return or bypass routes."
  alias Instantflow.WorkflowCatalog.Graph.Routes

  @width 220
  @height 76
  @column_gap 80
  @margin 18

  def layout(definition, focus \\ "") do
    stages = definition["stages"] || []
    ids = MapSet.new(stages, & &1["key"])

    edges =
      for edge <- definition["transitions"] || [],
          edge["from"] in ids and edge["to"] in ids do
        %{
          id: edge["key"],
          from: edge["from"],
          to: edge["to"],
          kind: edge["kind"],
          label: edge["label"] || "",
          label_lines: lines(edge["label"] || "", 148, 12)
        }
      end

    case stages do
      [] -> %{nodes: [], edges: [], width: 600, height: 160}
      _ -> arrange(stages, edges, focus)
    end
  end

  defp arrange(stages, edges, focus) do
    first = Enum.find(stages, & &1["initial"]) || hd(stages)
    ranks = ranks(stages, edges, first["key"])
    main = edges |> Enum.filter(&(&1.kind == "forward")) |> Enum.group_by(& &1.from)
    {spine, _} = visit(first["key"], main, {MapSet.new(), []})

    neighbors =
      edges
      |> Enum.filter(&(&1.from == focus or &1.to == focus))
      |> Enum.flat_map(&[&1.from, &1.to])
      |> MapSet.new()
      |> MapSet.put(focus)

    incoming = Enum.group_by(edges, & &1.to, & &1.from)

    # Keep downward branches close to their predecessors. The author’s stage
    # order breaks ties and forward stages retain the first column.
    {rows, _} =
      stages
      |> Enum.group_by(&ranks[&1["key"]])
      |> Enum.sort()
      |> Enum.map_reduce(%{}, fn {_, row}, columns ->
        sorted =
          Enum.sort_by(row, fn stage ->
            key = stage["key"]

            parents =
              for id <- Map.get(incoming, key, []),
                  ranks[id] < ranks[key],
                  col = columns[id],
                  do: col

            center = if parents == [], do: 0, else: Enum.sum(parents) / length(parents)
            {key not in spine, center}
          end)

        updated = sorted |> Enum.map(& &1["key"]) |> Enum.with_index() |> Map.new()
        {sorted, Map.merge(columns, updated)}
      end)

    nodes =
      for {row, rank} <- Enum.with_index(rows), {stage, col} <- Enum.with_index(row) do
        id = stage["key"]
        label = stage["label"] || id

        %{
          id: id,
          label: label,
          lines: lines(label, @width - 32, 15),
          width: @width,
          height: @height,
          rank: rank,
          col: col,
          last_col: length(row) - 1,
          initial: stage["initial"],
          terminal: stage["terminal"],
          focused?: id == focus,
          dimmed?: focus != "" and id not in neighbors
        }
      end

    positions = Map.new(nodes, &{&1.id, &1})
    routes = Routes.plan(edges, positions)
    {left, right} = Routes.margins(routes)

    {positions, bottom} =
      Enum.map_reduce(Enum.with_index(rows), @margin, fn {row, rank}, y ->
        next = y + @height + Routes.gap(routes, rank)

        {Enum.map(row, fn stage ->
           node = positions[stage["key"]]
           Map.merge(node, %{x: left + @margin + node.col * (@width + @column_gap), y: y})
         end), next}
      end)

    nodes = List.flatten(positions)
    boundary = nodes |> Enum.map(&(&1.x + @width)) |> Enum.max()
    geometry = Routes.draw(routes, Map.new(nodes, &{&1.id, &1}), left + @margin, boundary, focus)
    height = max(bottom, geometry.label_bottom + @margin)

    %{
      nodes: nodes,
      edges: geometry.edges,
      width: max(boundary + right + @margin, geometry.label_right + @margin),
      height: height
    }
  end

  # Longest paths in forward traversal order preserve intermediate work when
  # a workflow also offers a shortcut. An edge back to an ancestor is a return.
  defp ranks(stages, edges, first) do
    forward =
      edges
      |> Enum.reject(&(&1.kind in ~w(cancellation resubmission reopening)))
      |> Enum.sort_by(&(&1.kind != "forward"))
      |> Enum.group_by(& &1.from)

    keys = [first | Enum.map(stages, & &1["key"])]

    Enum.reduce(keys, {%{}, MapSet.new()}, fn key, {ranked, visited} ->
      {visited, order} = visit(key, forward, {visited, []})

      case order do
        [] ->
          {ranked, visited}

        _ ->
          index = order |> Enum.with_index() |> Map.new()

          start =
            if map_size(ranked) == 0 do
              0
            else
              # A cancellation-only sink can share the row of the furthest stage that reaches it.
              edges
              |> Enum.filter(&(&1.to == key && Map.has_key?(ranked, &1.from)))
              |> Enum.map(&max(1, ranked[&1.from]))
              |> Enum.max(fn -> Enum.max(Map.values(ranked)) + 1 end)
            end

          result =
            Enum.reduce(order, Map.put(ranked, key, start), fn id, acc ->
              Enum.reduce(Map.get(forward, id, []), acc, fn edge, acc ->
                if Map.get(index, edge.to, -1) > index[id] do
                  Map.update(acc, edge.to, acc[id] + 1, &max(&1, acc[id] + 1))
                else
                  acc
                end
              end)
            end)

          {result, visited}
      end
    end)
    |> elem(0)
  end

  defp visit(id, edges, {seen, order}) do
    if id in seen do
      {seen, order}
    else
      {seen, order} =
        Enum.reduce(Map.get(edges, id, []), {MapSet.put(seen, id), order}, fn edge, state ->
          visit(edge.to, edges, state)
        end)

      {seen, [id | order]}
    end
  end

  # Use conservative font advances for mixed case, wide glyphs and unbroken identifiers.
  # The full published name remains in the accessible title and inspection view.
  defp lines(text, width, size) do
    {first, rest} = take_line(String.graphemes(String.trim(text)), width, size)

    case rest do
      [] ->
        [first]

      _ ->
        {second, remainder} = take_line(rest, width, size)

        if remainder == [] do
          [first, second]
        else
          {last, _} = take_line(String.graphemes(second), width - size, size)
          [first, last <> "…"]
        end
    end
  end

  defp take_line(chars, width, size) do
    {fit, rest} = Enum.split(chars, count_fit(chars, width / size, 0))

    {line, rest} =
      if rest != [] && List.first(rest) != " " && " " in fit do
        last_space = length(fit) - Enum.find_index(Enum.reverse(fit), &(&1 == " ")) - 1
        {line, tail} = Enum.split(fit, last_space + 1)
        {line, tail ++ rest}
      else
        {fit, rest}
      end

    {line |> Enum.join() |> String.trim(), Enum.drop_while(rest, &(&1 == " "))}
  end

  defp count_fit([], _, count), do: count

  defp count_fit([c | rest], room, count) do
    advance =
      cond do
        c in [" ", "i", "j", "l", "I", ".", ",", ":", ";", "!"] -> 0.36
        c in ~w(m w M W @) -> 1.0
        c =~ ~r/^[\p{Ll}\d-]/u -> 0.65
        c =~ ~r/^\p{Lu}/u -> 0.78
        true -> 1.0
      end

    if room < advance, do: count, else: count_fit(rest, room - advance, count + 1)
  end
end
