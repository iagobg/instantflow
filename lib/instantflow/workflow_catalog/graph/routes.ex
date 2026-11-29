defmodule Instantflow.WorkflowCatalog.Graph.Routes do
  @moduledoc false
  @rail_gap 18
  @label_width 148
  @line_height 14

  def plan(edges, nodes) do
    edges =
      Enum.map(edges, fn edge ->
        source = nodes[edge.from]
        target = nodes[edge.to]

        side =
          cond do
            edge.kind == "cancellation" -> :right
            target.rank == source.rank + 1 -> :local
            target.rank > source.rank -> :right
            source.col > 0 -> :right
            true -> :left
          end

        rail = if side != :local, do: {side, edge.to, edge.kind, edge.label}

        Map.merge(edge, %{
          side: side,
          rail: rail,
          source_face: face(source, side, :bottom),
          target_face: face(target, side, :top),
          source_rank: source.rank,
          target_rank: target.rank
        })
      end)

    banks = banks(edges)

    ports =
      edges
      |> Enum.flat_map(fn e ->
        center = e.side == :local and nodes[e.from].col == nodes[e.to].col

        [
          {{e.from, e.source_face}, {:from, e.id}, center, nodes[e.to].col - nodes[e.from].col},
          {{e.to, e.target_face}, {:to, e.rail || e.id}, center,
           nodes[e.from].col - nodes[e.to].col}
        ]
      end)
      |> Enum.group_by(&elem(&1, 0))
      |> Map.new(fn {key, entries} -> {key, distribute(Enum.uniq_by(entries, &elem(&1, 1)))} end)

    # Put each horizontal segment in a track between the rows it separates.
    # A shared rail enters its destination once regardless of the number of sources.
    tracks =
      Enum.flat_map(edges, fn e ->
        if e.side == :local do
          span = Enum.min_max([nodes[e.from].col, nodes[e.to].col])
          [{e.source_rank, {1, e.id}, span, 16 + @line_height * length(e.label_lines)}]
        else
          if(e.source_face == :bottom, do: [{e.source_rank, {0, e.id}, {0, 0}, 12}], else: []) ++
            if e.target_face == :top, do: [{e.target_rank - 1, {2, e.rail}, {0, 0}, 12}], else: []
        end
      end)
      |> Enum.uniq()
      |> Enum.group_by(&elem(&1, 0))
      |> Map.new(fn {rank, tracks} ->
        # Parallel branches with disjoint column spans can share a track.
        bands =
          tracks
          |> Enum.group_by(fn {_, {kind, _}, _, _} -> kind end)
          |> Enum.sort()
          |> Enum.flat_map(fn {_, tracks} ->
            slots = assign_lanes(Enum.map(tracks, fn {_, id, span, _} -> {id, span} end))
            tracks |> Enum.group_by(fn {_, id, _, _} -> slots[id] end) |> Enum.sort()
          end)

        {offsets, depth} =
          Enum.map_reduce(bands, 8, fn {_, band}, offset ->
            next = offset + Enum.max(Enum.map(band, &elem(&1, 3)))
            {Enum.map(band, fn {_, id, _, _} -> {id, next} end), next}
          end)

        {rank, %{positions: offsets |> List.flatten() |> Map.new(), depth: depth + 12}}
      end)

    %{edges: edges, banks: banks, ports: ports, tracks: tracks}
  end

  defp face(%{col: 0}, :left, _), do: :left
  defp face(%{col: col, last_col: col}, :right, _), do: :right
  defp face(_, _, default), do: default

  defp distribute(entries) do
    case Enum.find(entries, &elem(&1, 2)) do
      nil ->
        fractions(entries, 0, 1)

      center ->
        {left, right} = Enum.split_with(List.delete(entries, center), &(elem(&1, 3) < 0))

        Map.merge(fractions(left, 0, 0.5), fractions(right, 0.5, 1))
        |> Map.put(elem(center, 1), 0.5)
    end
  end

  defp fractions(entries, first, last) do
    n = length(entries) + 1

    entries
    |> Enum.with_index(1)
    |> Map.new(fn {item, i} ->
      {elem(item, 1), first + (last - first) * i / n}
    end)
  end

  # Disjoint spans can use the same outside lane. Preserve publication order
  # when two equally good lanes are available.
  defp banks(edges) do
    edges
    |> Enum.reject(&is_nil(&1.rail))
    |> Enum.group_by(& &1.side)
    |> Enum.flat_map(fn {_, edges} ->
      edges
      |> Enum.with_index()
      |> Enum.group_by(fn {e, _} -> e.rail end)
      |> Enum.sort_by(fn {_, list} -> elem(hd(list), 1) end)
      |> Enum.map(fn {rail, group} ->
        ranks = Enum.flat_map(group, fn {e, _} -> [e.source_rank, e.target_rank] end)
        {rail, Enum.min_max(ranks)}
      end)
      |> assign_lanes()
    end)
    |> Map.new()
  end

  defp assign_lanes(spans) do
    {assignments, _} =
      Enum.map_reduce(spans, [], fn {key, {lo, hi} = span}, lanes ->
        available =
          Enum.find_index(lanes, fn used ->
            Enum.all?(used, fn {a, b} -> hi < a or lo > b end)
          end)

        if is_nil(available) do
          {{key, length(lanes)}, lanes ++ [[span]]}
        else
          {{key, available}, List.update_at(lanes, available, &[span | &1])}
        end
      end)

    Map.new(assignments)
  end

  def margins(%{banks: banks}) do
    margin = fn side ->
      lanes = for {{s, _, _, _}, i} <- banks, s == side, do: i
      if lanes == [], do: 0, else: 24 + Enum.max(lanes) * @rail_gap + @label_width + 12
    end

    {margin.(:left), margin.(:right)}
  end

  def gap(%{tracks: tracks}, rank), do: if(tracks[rank], do: tracks[rank].depth, else: 24)

  def draw(plan, nodes, left, right, focus) do
    geometry =
      Enum.map(plan.edges, fn e ->
        source = nodes[e.from]
        target = nodes[e.to]
        start = port(source, e.source_face, plan.ports[{e.from, e.source_face}][{:from, e.id}])

        finish =
          port(target, e.target_face, plan.ports[{e.to, e.target_face}][{:to, e.rail || e.id}])

        {points, x, y, anchor, span} =
          if e.side == :local do
            y = source.y + source.height + plan.tracks[source.rank].positions[{1, e.id}]
            {sx, _} = start
            {tx, _} = finish
            {x, anchor} = if sx == tx, do: {sx + 10, "start"}, else: {div(sx + tx, 2), "middle"}

            points = if sx == tx, do: [start, finish], else: [start, {sx, y}, {tx, y}, finish]
            {points, x, y - 5 - (length(e.label_lines) - 1) * @line_height, anchor, 0}
          else
            offset = 24 + @rail_gap * plan.banks[e.rail]

            {lane, label_x, anchor} =
              if e.side == :left,
                do: {left - offset, left - offset - 8, "end"},
                else: {right + offset, right + offset + 8, "start"}

            {sx, sy} = start
            {tx, ty} = finish

            exit_y =
              if e.source_face == :bottom,
                do: sy + plan.tracks[source.rank].positions[{0, e.id}],
                else: sy

            entry_y =
              if e.target_face == :top do
                track = plan.tracks[target.rank - 1]
                ty - track.depth + track.positions[{2, e.rail}]
              else
                ty
              end

            {[start, {sx, exit_y}, {lane, exit_y}, {lane, entry_y}, {tx, entry_y}, finish],
             label_x, div(exit_y + entry_y, 2), anchor, Enum.min_max([exit_y, entry_y])}
          end

        e
        |> Map.merge(%{
          path: path(points),
          label_x: x,
          label_y: y,
          anchor: anchor,
          span: span,
          secondary?: e.side != :local or e.kind != "forward",
          dimmed?: focus != "" and focus not in [e.from, e.to],
          title: "#{source.label} → #{target.label}: #{e.label}"
        })
      end)

    labels = rail_labels(geometry)

    edges =
      geometry
      |> Enum.map(fn edge ->
        case labels[edge.rail] do
          nil -> Map.put(edge, :show_label?, true)
          {id, y} -> Map.merge(edge, %{show_label?: edge.id == id, label_y: y})
        end
        |> Map.drop([:rail, :side, :span, :source_face, :target_face, :source_rank, :target_rank])
      end)
      |> Enum.sort_by(&(not &1.dimmed?))

    shown = Enum.filter(edges, & &1.show_label?)

    %{
      edges: edges,
      label_right: Enum.max(for(e <- shown, do: e.label_x + label_span(e.anchor)), fn -> 0 end),
      label_bottom:
        Enum.max(for(e <- shown, do: e.label_y + @line_height * length(e.label_lines)), fn ->
          0
        end)
    }
  end

  defp rail_labels(edges) do
    edges
    |> Enum.reject(&is_nil(&1.rail))
    |> Enum.group_by(& &1.rail)
    |> Enum.map(fn {rail, group} ->
      # Label the portion every branch actually traverses. Its position stays
      # fixed when the highlighted source changes to a shorter branch.
      lower = group |> Enum.map(&elem(&1.span, 0)) |> Enum.max()
      upper = group |> Enum.map(&elem(&1.span, 1)) |> Enum.min()
      active = Enum.find(group, &(not &1.dimmed?)) || hd(group)
      {rail, active.id, div(lower + upper, 2), length(active.label_lines)}
    end)
    |> Enum.group_by(fn {{side, _, _, _}, _, _, _} -> side end)
    |> Enum.flat_map(fn {_side, labels} ->
      {placed, _} =
        labels
        |> Enum.sort_by(fn {rail, _, y, _} -> {y, rail} end)
        |> Enum.map_reduce(14, fn {rail, id, y, lines}, after_y ->
          y = max(after_y, y)
          {{rail, {id, y}}, y + lines * @line_height + 8}
        end)

      placed
    end)
    |> Map.new()
  end

  defp label_span("start"), do: @label_width
  defp label_span("middle"), do: div(@label_width, 2)
  defp label_span("end"), do: 0

  defp port(n, :left, f), do: {n.x, n.y + inset_port(n.height, f)}
  defp port(n, :right, f), do: {n.x + n.width, n.y + inset_port(n.height, f)}
  defp port(n, :top, f), do: {n.x + inset_port(n.width, f), n.y}
  defp port(n, :bottom, f), do: {n.x + inset_port(n.width, f), n.y + n.height}

  # Keep arrows off the rounded corners when a stage has many routes.
  defp inset_port(size, f), do: 10 + round((size - 20) * f)

  defp path(points) do
    [{x, y} | rest] = Enum.dedup(points)

    {segments, _} =
      Enum.map_reduce(rest, {x, y}, fn
        {same_x, y} = dest, {same_x, _} -> {"V #{y}", dest}
        {x, _} = dest, _ -> {"H #{x}", dest}
      end)

    Enum.join(["M #{x} #{y}" | segments], " ")
  end
end
