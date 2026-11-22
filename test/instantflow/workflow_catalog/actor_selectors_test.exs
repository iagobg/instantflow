defmodule Instantflow.WorkflowCatalog.ActorSelectorsTest do
  use ExUnit.Case, async: true

  alias Instantflow.WorkflowCatalog.{ActorSelectors, Authoring, Templates}

  test "options use declared roles and department bindings in declaration order" do
    definition = Templates.starter("field_visit", "Visitas", "field_trip")
    options = ActorSelectors.options(definition)

    assert Enum.map(options.roles, &elem(&1, 1)) ==
             Enum.map(definition["role_requirements"], & &1["key"])

    assert Enum.map(options.departments, &elem(&1, 1)) ==
             for(%{"type" => "department", "key" => key} <- definition["bindings"], do: key)

    for {_, role} <- options.roles do
      refute List.keymember?(options.fixed, role <> ":shared_budget", 1)
      assert List.keymember?(options.assigned, role <> ":", 1)

      for {_, department} <- options.departments do
        assert List.keymember?(options.fixed, role <> ":" <> department, 1)
      end
    end
  end

  test "approval fixed-pair inputs reject assigned-department tokens and malformed or unknown bindings" do
    definition = Templates.starter("field_visit", "Visitas", "field_trip")

    for token <- [
          "safety:",
          "safety",
          ":safety_department",
          "safety:safety_department:extra",
          "safety:shared_budget"
        ] do
      assert {:error, _} =
               Authoring.change(definition, "transitions", nil, "approve", %{
                 "fixed_department_actors" => [token]
               })
    end
  end

  test "section access validates the declared target and retains qualified identity on a partial save" do
    definition = Templates.starter("counseling", "Orientação", "incident")

    assert {:ok, updated, "counselor:assigned_user"} =
             Authoring.change_item(definition, "access", "support", "counselor:assigned_user", %{
               "edit_stages" => []
             })

    [rule] = Authoring.items(updated, "access", "support")

    assert rule == %{
             "scope" => "assigned_user",
             "role" => "counselor",
             "assignment_key" => "support",
             "read" => true,
             "edit_stages" => []
           }

    for params <- [
          %{"assignment_key" => "report"},
          %{"role" => "unknown"},
          %{"scope" => "guardian"},
          %{"scope" => "workflow_department", "department_binding" => "missing"},
          %{"scope" => "participant", "relationship" => "missing"}
        ] do
      assert {:error, _} =
               Authoring.change(updated, "access", "support", "counselor:assigned_user", params)
    end
  end

  test "editing an approval keeps unrepresented participant actors and their original position" do
    definition = Templates.starter("admissions", "Inscrições", "enrollment")

    family = %{"role" => "guardian", "scope" => "participant", "relationship" => "family"}
    requester = %{"role" => "guardian", "scope" => "requester"}
    original = [family, requester]

    definition =
      update_in(
        definition,
        ["transitions", Access.filter(&(&1["key"] == "resubmit"))],
        &Map.put(&1, "actors", original)
      )

    {:ok, edited} =
      Authoring.change(definition, "transitions", nil, "resubmit", %{"label" => "Continuar"})

    assert Enum.find(edited["transitions"], &(&1["key"] == "resubmit"))["actors"] == original

    {:ok, edited} =
      Authoring.change(edited, "transitions", nil, "resubmit", %{"requester_roles" => []})

    assert Enum.find(edited["transitions"], &(&1["key"] == "resubmit"))["actors"] == [family]
  end
end
