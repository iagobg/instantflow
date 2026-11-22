defmodule Instantflow.WorkflowCatalog.IncidentAuthoringTest do
  use ExUnit.Case, async: true
  alias Instantflow.WorkflowCatalog.{Authoring, Definition, Templates}

  setup do
    blank = Templates.starter("student_support", "Acompanhamento de estudantes")

    additions = [
      {"roles", %{"key" => "dean", "label" => "Direção"}},
      {"roles", %{"key" => "counselor", "label" => "Orientação"}},
      {"bindings", %{"key" => "dean_department", "label" => "Direção"}},
      {"bindings", %{"key" => "support_department", "label" => "Orientação"}},
      {"stages", %{"key" => "triage", "label" => "Triagem"}},
      {"stages", %{"key" => "followup", "label" => "Acompanhamento"}}
    ]

    definition =
      Enum.reduce(additions, blank, fn {collection, params}, d ->
        {:ok, updated} = Authoring.change(d, collection, nil, nil, params)
        updated
      end)

    definition =
      Enum.reduce(
        [{"draft", "triage"}, {"triage", "followup"}, {"followup", "closed"}],
        definition,
        fn {from, to}, d ->
          {:ok, updated} =
            Authoring.change(d, "transitions", nil, nil, %{
              "key" => "#{from}_to_#{to}",
              "label" => "Avançar",
              "from" => from,
              "to" => to,
              "department_roles" => ["dean"]
            })

          updated
        end
      )

    %{
      definition: definition,
      params: %{
        "key" => "support",
        "label" => "Notas de acompanhamento",
        "assignment_enabled" => true,
        "assignment_managers" => ["dean:dean_department"],
        "assignee_role" => "counselor",
        "assignee_department" => "support_department",
        "assignment_stages" => ["triage", "followup"],
        "assignee_only" => true,
        "assignee_edit_stages" => ["followup"]
      }
    }
  end

  test "replacing the starter requester with a teacher also updates who can file incidents", %{
    definition: d
  } do
    {:ok, d} =
      Authoring.change(d, "roles", nil, nil, %{
        "key" => "teacher",
        "label" => "Docente",
        "creates" => true
      })

    {:ok, d} = Authoring.remove(d, "roles", nil, "requester")
    assert d["creation"]["roles"] == ["teacher"]
  end

  test "a blank form creates the school's private assignment policy and reopens it", %{
    definition: d,
    params: params
  } do
    {:ok, result} = Authoring.change(d, "sections", nil, nil, params)
    created = List.last(result["sections"])

    school = Templates.starter("school", "Escola", "incident")
    demo = Enum.find(school["sections"], &(&1["key"] == "support"))

    assert Map.take(created, ~w(assignment access classification)) ==
             Map.take(demo, ~w(assignment access classification))

    assert :ok = Definition.validate(result)

    reopened = Authoring.form(created, result) |> Ecto.Changeset.apply_changes()
    assert reopened.assignee_only
    assert reopened.assignment_managers == ["dean:dean_department"]
    assert reopened.assignee_edit_stages == ["followup"]

    {:ok, renamed} =
      Authoring.change(result, "sections", nil, "support", %{"label" => "Novo nome"})

    assert List.last(renamed["sections"]) == Map.put(created, "label", "Novo nome")

    {:ok, off} =
      Authoring.change(result, "sections", nil, "support", %{"assignment_enabled" => false})

    assert List.last(off["sections"]) == Map.delete(created, "assignment")
    assert {:error, _} = Definition.validate(off)
  end

  test "assignment alone leaves current access intact, exclusive access replaces it explicitly",
       %{definition: d, params: params} do
    [request] = d["sections"]
    shared = %{params | "key" => request["key"], "assignee_only" => false}

    {:ok, result} = Authoring.change(d, "sections", nil, request["key"], shared)
    [created] = result["sections"]
    assert created["access"] == request["access"]

    {:ok, private} =
      Authoring.change(result, "sections", nil, request["key"], %{
        "assignee_only" => true,
        "assignee_edit_stages" => ["followup"]
      })

    [restricted] = private["sections"]

    assert [%{"scope" => "assigned_user", "assignment_key" => "request", "role" => "counselor"}] =
             restricted["access"]

    {:ok, separate_rules} =
      Authoring.change(private, "sections", nil, request["key"], %{"assignee_only" => false})

    assert separate_rules == private
  end

  test "partial edits and mixed manager scopes preserve declared authority", %{
    definition: d,
    params: params
  } do
    {:ok, result} =
      Authoring.change(
        d,
        "sections",
        nil,
        nil,
        Map.put(params, "assignment_managers", ["dean:dean_department", "dean:"])
      )

    section = List.last(result["sections"])
    requester = %{"role" => "requester", "scope" => "requester"}

    fixed = %{
      "role" => "dean",
      "scope" => "workflow_department",
      "department_binding" => "dean_department"
    }

    assigned_department = %{"role" => "dean", "scope" => "assigned_department"}
    assert section["assignment"]["managers"] == [fixed, assigned_department]

    imported =
      put_in(section, ["assignment", "managers"], [fixed, requester, assigned_department])

    definition = Map.update!(result, "sections", &List.replace_at(&1, -1, imported))

    {:ok, changed} =
      Authoring.change(definition, "sections", nil, "support", %{
        "assignment_managers" => ["dean:"]
      })

    assert List.last(changed["sections"])["assignment"]["managers"] == [
             requester,
             assigned_department
           ]
  end

  test "invalid controls do not create ineffective or overbroad assignment rules", %{
    definition: d,
    params: params
  } do
    for invalid <- [
          %{"assignee_department" => "absent"},
          %{"assignee_role" => "absent"},
          %{"assignment_managers" => []},
          %{"assignment_managers" => ["unknown:dean_department"]},
          %{"assignment_managers" => ["dean:unknown"]},
          %{"assignment_stages" => []},
          %{"assignment_stages" => ["unknown"]},
          %{"assignee_edit_stages" => ["unknown"]}
        ] do
      assert {:error, _} = Authoring.change(d, "sections", nil, nil, Map.merge(params, invalid))
    end
  end
end
