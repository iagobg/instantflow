defmodule Instantflow.WorkflowCatalog.PurchasingAuthoringTest do
  use ExUnit.Case, async: true

  alias Instantflow.WorkflowCatalog.{Authoring, Definition, Templates}

  setup do
    blank = Templates.starter("office", "Compras de materiais")

    {:ok, d} =
      Authoring.change(blank, "bindings", nil, nil, %{
        "key" => "supplies",
        "label" => "Materiais",
        "type" => "budget"
      })

    d =
      Enum.reduce(
        [{"price", "money"}, {"ordered", "integer"}, {"delivered", "integer"}],
        d,
        fn {key, type}, acc ->
          {:ok, changed} =
            Authoring.change(acc, "fields", "request", nil, %{
              "key" => key,
              "type" => type,
              "label" => key
            })

          changed
        end
      )

    %{definition: d}
  end

  test "budget binding and the five typed effects can be authored in a blank process", %{
    definition: d
  } do
    assert d["capabilities"] == ["core", "finance"]

    assert Enum.any?(
             d["bindings"],
             &(&1 == %{"key" => "supplies", "type" => "budget", "label" => "Materiais"})
           )

    for {operation, fields} <- [
          {"reserve", %{"amount_field" => "request.price"}},
          {"post", %{"amount_field" => "request.price"}},
          {"release", %{}},
          {"reverse", %{}},
          {"complete",
           %{"quantity_field" => "request.ordered", "received_field" => "request.delivered"}}
        ] do
      params =
        Map.merge(fields, %{
          "finance_operation" => operation,
          "account_binding" => "supplies",
          "fixed_department_actors" => ["reviewer:responsible"],
          "department_roles" => [""],
          "department_binding" => "responsible"
        })

      {:ok, result} = Authoring.change(d, "transitions", nil, "complete", params)
      assert :ok = Definition.validate(result)
      assert [edge] = result["transitions"]

      assert edge["finance"] ==
               Map.merge(fields, %{"operation" => operation, "account_binding" => "supplies"})

      assert edge["department_binding"] == "responsible"

      assert edge["actors"] == [
               %{
                 "role" => "reviewer",
                 "scope" => "workflow_department",
                 "department_binding" => "responsible"
               }
             ]

      assert edge["finance_sensitive"] == operation in ~w(reserve reverse)
      assert edge["require_reason"] == (operation == "reverse")

      form = Authoring.form(edge, result) |> Ecto.Changeset.apply_changes()
      assert form.finance_operation == operation
      assert form.fixed_department_actors == ["reviewer:responsible"]
    end
  end

  test "editing an unrelated control preserves a school's effects, reset rules and approval routes" do
    d = Templates.starter("school", "Escola", "requisition")

    for edge <- d["transitions"] do
      {:ok, updated} =
        Authoring.change(d, "transitions", nil, edge["key"], %{"label" => "Novo nome"})

      result = Enum.find(updated["transitions"], &(&1["key"] == edge["key"]))

      for key <- ~w(finance actors department_binding reset guard),
          do: assert(result[key] == edge[key])
    end
  end

  test "switching and removing an effect clears its obsolete inputs", %{definition: d} do
    {:ok, reserved} =
      Authoring.change(d, "transitions", nil, "complete", %{
        "finance_operation" => "reserve",
        "account_binding" => "supplies",
        "amount_field" => "request.price"
      })

    {:ok, released} =
      Authoring.change(reserved, "transitions", nil, "complete", %{
        "finance_operation" => "release"
      })

    assert [edge] = released["transitions"]
    assert edge["finance"] == %{"operation" => "release", "account_binding" => "supplies"}

    {:ok, cleared} =
      Authoring.change(released, "transitions", nil, "complete", %{"finance_operation" => ""})

    assert [edge] = cleared["transitions"]
    refute Map.has_key?(edge, "finance")
  end

  test "explicit blank controls remove the guard, routing and former approval authority" do
    d = Templates.starter("school", "Escola", "requisition")

    params = %{
      "guard_op" => "",
      "department_binding" => "",
      "requester_roles" => [],
      "department_roles" => ["head"]
    }

    assert {:ok, changed} = Authoring.change(d, "transitions", nil, "submit", params)
    edge = Enum.find(changed["transitions"], &(&1["key"] == "submit"))
    assert edge["guard"] == nil
    refute Map.has_key?(edge, "department_binding")
    assert edge["actors"] == [%{"role" => "head", "scope" => "assigned_department"}]
  end

  test "wrong money, quantity, budget and actor selections fail during editing", %{definition: d} do
    base = %{
      "finance_operation" => "reserve",
      "account_binding" => "supplies",
      "amount_field" => "request.price"
    }

    for invalid <- [
          %{"finance_operation" => "pay"},
          %{"account_binding" => "responsible"},
          %{"department_binding" => "supplies"},
          %{"amount_field" => "request.ordered"},
          %{
            "finance_operation" => "complete",
            "quantity_field" => "request.ordered",
            "received_field" => "request.ordered"
          },
          %{
            "finance_operation" => "complete",
            "quantity_field" => "request.price",
            "received_field" => "request.delivered"
          },
          %{"fixed_department_actors" => ["reviewer:supplies"]},
          %{"fixed_department_actors" => ["nobody:responsible"]}
        ] do
      assert {:error, _reason} =
               Authoring.change(d, "transitions", nil, "complete", Map.merge(base, invalid))
    end

    assert {:error, _} =
             Authoring.change(d, "bindings", nil, "supplies", %{"type" => "department"})
  end
end
