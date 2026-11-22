defmodule Instantflow.Finance.DefinitionTest do
  use ExUnit.Case, async: true
  alias Instantflow.WorkflowCatalog.{Authoring, Definition, Interchange}

  test "typed positive field selection reproduces the purchasing submission rule" do
    definition =
      File.read!(Application.app_dir(:instantflow, "priv/workflows/requisition.json"))
      |> Jason.decode!()

    [submit | _] = definition["transitions"]
    refs = ~w(request.amount request.quantity)

    params = %{
      "key" => "submit_copy",
      "label" => "Enviar proposta",
      "from" => "draft",
      "to" => "academic",
      "requester_roles" => ["requester"],
      "guard_op" => "positive_fields",
      "guard_positive_fields" => refs
    }

    assert {:ok, updated} = Authoring.change(definition, "transitions", nil, nil, params)
    edge = List.last(updated["transitions"])
    assert edge["guard"] == submit["guard"]
    reordered = Map.put(params, "guard_positive_fields", Enum.reverse(refs))
    assert {:ok, edited} = Authoring.change(updated, "transitions", nil, edge["key"], reordered)
    assert List.last(edited["transitions"])["guard"] == submit["guard"]
    fields = Definition.fields(updated)

    for {amount, quantity, allowed?} <- [
          {1, 1, true},
          {1, 0, false},
          {-1, 1, false},
          {nil, 1, false}
        ] do
      values = %{"request.amount" => amount, "request.quantity" => quantity}

      assert Instantflow.WorkflowRuntime.Guards.pass?(edge["guard"], values, fields, []) ==
               allowed?
    end

    form = Authoring.form(edge, updated)
    assert Ecto.Changeset.get_field(form, :guard_op) == "positive_fields"
    assert Ecto.Changeset.get_field(form, :guard_positive_fields) == refs

    for invalid <- [[], ["request.summary"], ["request.missing"], [hd(refs), hd(refs)]] do
      assert {:error, :invalid_control} =
               Authoring.change(
                 definition,
                 "transitions",
                 nil,
                 nil,
                 Map.put(params, "guard_positive_fields", invalid)
               )
    end
  end

  test "finance templates validate and preserve effects through interchange and typed authoring" do
    for name <- ~w(requisition field_trip) do
      d =
        File.read!(Application.app_dir(:instantflow, "priv/workflows/#{name}.json"))
        |> Jason.decode!()

      assert :ok = Definition.validate(d)
      assert {:ok, ^d} = d |> Interchange.encode() |> Interchange.decode()

      for edge <- d["transitions"] do
        params =
          Authoring.form(edge, d)
          |> Ecto.Changeset.apply_changes()
          |> Map.new(fn {k, v} -> {Atom.to_string(k), v} end)

        assert {:ok, updated} = Authoring.change(d, "transitions", nil, edge["key"], params)

        assert Enum.find(updated["transitions"], &(&1["key"] == edge["key"]))["finance"] ==
                 edge["finance"]

        assert :ok = Definition.validate(updated)
      end

      invalid =
        update_in(d["transitions"], fn edges ->
          Enum.map(edges, fn edge ->
            if edge["finance"],
              do: put_in(edge, ["finance", "account_binding"], "foreign"),
              else: edge
          end)
        end)

      assert {:error, _} = Definition.validate(invalid)
    end
  end
end
