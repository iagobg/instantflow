defmodule Instantflow.WorkflowRuntime.InstantGuardsTest do
  use Instantflow.DataCase, async: true
  import Instantflow.WorkflowFixtures
  alias Instantflow.WorkflowRuntime.Guards

  test "published equality and membership guards admit equivalent instants and reject another second" do
    f = workflow_fixture()
    moment = "request.moment"
    utc = "2026-11-29T12:00:00Z"

    definition =
      f.definition
      |> update_in(
        ["sections", Access.at(0), "fields"],
        &(&1 ++ [%{"key" => "moment", "label" => "Horário", "type" => "datetime"}])
      )

    Enum.reduce(
      [
        %{"op" => "eq", "value" => utc},
        %{"op" => "in", "value" => ["2026-11-28T12:00:00Z", utc]}
      ],
      f.version,
      fn guard, previous ->
        updated =
          put_in(
            definition,
            ["transitions", Access.at(0), "guard"],
            Map.put(guard, "field", moment)
          )

        {:ok, version} =
          Instantflow.WorkflowCatalog.publish(f.admin, updated, f.bindings, previous.number)

        id = create_ticket(%{f | version: version})

        assert {:ok, _} =
                 save(f.requester, id, Map.put(values(), "moment", "2026-11-29T09:00:01-03:00"))

        assert {:error, :guard_failed} = transition(f.requester, id, "submit")

        assert {:ok, _} =
                 save(
                   f.requester,
                   id,
                   Map.put(values(), "moment", "2026-11-29T09:00:00.000-03:00")
                 )

        assert {:ok, _} = transition(f.requester, id, "submit")
        version
      end
    )
  end

  test "civil dates and text retain exact equality and membership semantics" do
    for {type, stored, other} <- [
          {"date", "2026-11-29", "2026-11-28"},
          {"short_text", "2026-11-29T09:00:00-03:00", "2026-11-29T12:00:00Z"}
        ],
        op <- ["eq", "in"] do
      fields = %{"f" => %{"type" => type}}

      guard = fn v ->
        %{"field" => "f", "op" => op, "value" => if(op == "in", do: [v], else: v)}
      end

      assert Guards.pass?(guard.(stored), %{"f" => stored}, fields, [])
      refute Guards.pass?(guard.(other), %{"f" => stored}, fields, [])
    end
  end
end
