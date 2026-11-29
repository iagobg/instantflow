defmodule Instantflow.WorkflowCatalog.GraphRoutesTest do
  use ExUnit.Case, async: true
  alias Instantflow.WorkflowCatalog.Graph

  test "school trip keeps each action, shares repeated side routes, and does not move when inspected" do
    definition = example("field_trip")
    board = Graph.layout(definition)
    nodes = Map.new(board.nodes, &{&1.id, &1})
    main = ~w(draft academic finance purchase safety complete)

    assert [_, _, _, _, _, _] = ys = Enum.map(main, &nodes[&1].y)
    assert ys == Enum.sort(ys)
    assert length(Enum.uniq(Enum.map(main, &nodes[&1].x))) == 1
    assert nodes["cancelled"].x > nodes["complete"].x
    assert nodes["cancelled"].y == nodes["complete"].y
    assert length(board.edges) == length(definition["transitions"])
    assert Enum.count(board.edges, & &1.show_label?) == 8

    for {target, kind, count} <- [{"cancelled", "cancellation", 5}, {"draft", "forward", 4}] do
      routes = Enum.filter(board.edges, &(&1.to == target && &1.kind == kind))
      assert length(routes) == count
      assert Enum.count(routes, & &1.show_label?) == 1
      assert Enum.all?(routes, & &1.secondary?)
      assert routes |> Enum.map(&(points(&1.path) |> List.last())) |> Enum.uniq() |> length() == 1

      for route <- routes do
        focused = Graph.layout(definition, route.from)
        edge = Enum.find(focused.edges, &(&1.id == route.id))
        assert edge.show_label? and not edge.dimmed?
        assert signature(focused) == signature(board)
      end
    end

    check_geometry(board)
  end

  test "enrollment separates document corrections from the straight approval path and wraps long labels" do
    graph = Graph.layout(example("enrollment"))
    nodes = Map.new(graph.nodes, &{&1.id, &1})
    assert nodes["documents"].x == nodes["academic"].x
    assert nodes["correction"].x > nodes["academic"].x
    assert nodes["correction"].y == nodes["academic"].y
    assert Enum.join(nodes["payment"].lines, " ") == nodes["payment"].label
    assert length(nodes["payment"].lines) == 2
    assert Enum.all?(graph.edges, & &1.show_label?)
    check_geometry(graph)
  end

  test "shortcuts preserve dependencies, same-destination actions stay distinct and a self-loop returns to its node" do
    graph =
      Graph.layout(%{
        "stages" => stages(~w(a b c d isolated)),
        "transitions" => [
          edge("shortcut", "a", "d"),
          edge("begin", "a", "b"),
          edge("other", "a", "b"),
          edge("second", "b", "c"),
          edge("third", "c", "d"),
          edge("again", "c", "b"),
          edge("loop", "b", "b")
        ]
      })

    nodes = Map.new(graph.nodes, &{&1.id, &1})

    assert nodes["a"].y < nodes["b"].y and nodes["b"].y < nodes["c"].y and
             nodes["c"].y < nodes["d"].y

    assert Map.has_key?(nodes, "isolated")
    edges = Map.new(graph.edges, &{&1.id, &1})
    assert edges["shortcut"].secondary? and edges["again"].secondary?
    assert edges["begin"].path != edges["other"].path
    loop = points(edges["loop"].path)
    assert length(loop) >= 4 and hd(loop) != List.last(loop)
    check_geometry(graph)
  end

  test "parallel forward branches remain aligned when a later row is authored in reverse order" do
    graph =
      Graph.layout(%{
        "stages" => stages(~w(a b c e d)),
        "transitions" => [
          edge("left", "a", "b"),
          edge("right", "a", "c"),
          edge("left_out", "b", "d"),
          edge("right_out", "c", "e")
        ]
      })

    nodes = Map.new(graph.nodes, &{&1.id, &1})
    assert nodes["b"].x == nodes["d"].x and nodes["c"].x == nodes["e"].x
    edges = Map.new(graph.edges, &{&1.id, &1})
    assert edges["left_out"].label_y == edges["right_out"].label_y
    check_geometry(graph)
  end

  test "the full long name survives even when a two-line preview must truncate an unbroken word" do
    name = String.duplicate("W", 140)
    [a, b] = stages(~w(a b))

    graph =
      Graph.layout(%{
        "stages" => [Map.put(a, "label", name), b],
        "transitions" => [Map.put(edge("next", "a", "b"), "label", name)]
      })

    [node | _] = graph.nodes
    [edge] = graph.edges
    assert node.label == name
    assert [_, preview] = node.lines
    assert String.ends_with?(preview, "…")
    assert edge.label == name and String.contains?(edge.title, name)
    assert length(edge.label_lines) == 2
    assert String.ends_with?(List.last(edge.label_lines), "…")
    check_geometry(graph)
  end

  test "authored reference workflows and a dense cyclic graph keep transitions on node boundaries" do
    for name <- ~w(requisition incident resource_service simple_approval) do
      name |> example() |> Graph.layout() |> check_geometry()
    end

    # Include parallel cross-row paths, same-row routes, self-loops and returns
    # to interior columns. This exercises the channel above/below a crowded row.
    keys = for i <- 1..18, do: "stage#{i}"

    edges =
      for {key, i} <- Enum.with_index(keys), step <- [0, 1, 3, 7] do
        edge("edge#{i}_#{step}", key, Enum.at(keys, rem(i + step, length(keys))))
      end

    Graph.layout(%{"stages" => stages(keys), "transitions" => edges}) |> check_geometry()
  end

  defp stages(ids),
    do:
      Enum.map(
        ids,
        &%{"key" => &1, "label" => &1, "initial" => &1 == hd(ids), "terminal" => false}
      )

  defp edge(id, from, to),
    do: %{"key" => id, "from" => from, "to" => to, "kind" => "forward", "label" => id}

  defp example(name),
    do:
      :instantflow
      |> Application.app_dir("priv/workflows/#{name}.json")
      |> File.read!()
      |> Jason.decode!()

  defp signature(graph) do
    {graph.width, graph.height, Map.new(graph.nodes, &{&1.id, {&1.x, &1.y}}),
     Map.new(graph.edges, &{&1.id, {&1.path, &1.label_x, &1.label_y}})}
  end

  defp check_geometry(graph) do
    nodes = Map.new(graph.nodes, &{&1.id, &1})

    for edge <- graph.edges do
      path = points(edge.path)
      assert on_border?(nodes[edge.from], hd(path)), edge.title
      assert on_border?(nodes[edge.to], List.last(path)), edge.title
      assert Enum.all?(path, fn {x, y} -> x in 0..graph.width && y in 0..graph.height end)

      for [a, b] <- Enum.chunk_every(path, 2, 1, :discard), node <- graph.nodes do
        refute through?(a, b, node), "#{edge.id} crosses #{node.id}"
      end

      assert edge.label_x in 0..graph.width

      assert edge.label_y >= 12 &&
               edge.label_y + 14 * (length(edge.label_lines) - 1) < graph.height
    end
  end

  defp on_border?(n, {x, y}) do
    (x in [n.x, n.x + n.width] && y in n.y..(n.y + n.height)) ||
      (y in [n.y, n.y + n.height] && x in n.x..(n.x + n.width))
  end

  defp through?({x, a}, {x, b}, n),
    do: n.x < x && x < n.x + n.width && max(a, b) > n.y && min(a, b) < n.y + n.height

  defp through?({a, y}, {b, y}, n),
    do: n.y < y && y < n.y + n.height && max(a, b) > n.x && min(a, b) < n.x + n.width

  defp points(path) do
    ["M", x, y | commands] = String.split(path)
    start = {String.to_integer(x), String.to_integer(y)}

    [
      start
      | Enum.scan(Enum.chunk_every(commands, 2), start, fn
          ["H", x], {_, y} -> {String.to_integer(x), y}
          ["V", y], {x, _} -> {x, String.to_integer(y)}
        end)
    ]
  end
end
