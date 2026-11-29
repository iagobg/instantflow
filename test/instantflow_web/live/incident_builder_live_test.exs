defmodule InstantflowWeb.IncidentBuilderLiveTest do
  use InstantflowWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Instantflow.IdentityFixtures
  alias Instantflow.WorkflowCatalog.{Definition, Templates}

  test "a removed assignment points document diagnostics to a visible reviewer control" do
    model = Templates.starter("incidents", "Ocorrências", "incident")

    model =
      update_in(model, ["sections", Access.filter(&(&1["key"] == "support"))], fn section ->
        Map.delete(section, "assignment")
      end)

    assert {:error, errors} = Definition.validate(model)

    error =
      Enum.find(errors, &String.contains?(&1, "document_policy.reviewers[0].assignment_key"))

    assert %{
             id: "item_document_reviewer_scope",
             selection: {:item, "fields", "support", "attachment"}
           } =
             InstantflowWeb.PublicationDiagnostics.for_error(error, model)
  end

  test "a blank form can publish private counselor notes and share just the report with the assignee",
       %{conn: conn} do
    admin = staff_fixture()
    {:ok, draft} = Templates.new(admin, nil, "Acompanhamento escolar", "form")
    {:ok, editor, _} = live(login(conn, admin), ~p"/o/horizonte/modelos/#{draft.id}")

    editor |> form("#authoring-picker", picker: %{collection: "roles"}) |> render_submit()

    editor
    |> form("#template-item-form", item: %{key: "orientador", label: "Orientador"})
    |> render_submit()

    editor |> element("#new-private-section") |> render_click()
    assert has_element?(editor, "#item_assignee_only[checked]")
    assert has_element?(editor, "#section-assignment-privacy")

    editor
    |> form("#template-item-form",
      item: %{
        key: "acompanhamento",
        label: "Notas privadas",
        assignment_managers: ["reviewer:responsible"],
        assignee_role: "orientador",
        assignee_department: "responsible",
        assignment_stages: ["draft"],
        assignee_edit_stages: ["draft"]
      }
    )
    |> render_submit()

    assert has_element?(editor, "#item_assignee_only[checked]")
    assert has_element?(editor, "#item_assignee_role option[value=orientador][selected]")

    editor
    |> form("#authoring-picker", picker: %{collection: "fields", section: "acompanhamento"})
    |> render_submit()

    editor
    |> form("#template-item-form", item: %{key: "notas", label: "Anotações", type: "long_text"})
    |> render_submit()

    editor
    |> form("#authoring-picker", picker: %{collection: "access", section: "request"})
    |> render_submit()

    editor |> form("#template-item-form", item: %{scope: "assigned_user"}) |> render_change()
    assert has_element?(editor, "#item_assignment_key option[value=acompanhamento]")

    editor
    |> form("#template-item-form",
      item: %{role: "orientador", assignment_key: "acompanhamento", read: true}
    )
    |> render_submit()

    editor
    |> form("#template-mappings",
      mapping: %{
        roles: %{requester: ["teacher"], reviewer: ["dean"], orientador: ["counselor"]},
        departments: %{responsible: admin.department_id},
        assignment: "responsible"
      }
    )
    |> render_submit()

    editor |> element("#publish-template") |> render_click()
    editor |> element("#confirm-publish-template") |> render_click()
    assert has_element?(editor, "#published-version")
    {:ok, saved} = Templates.get(admin, draft.id)
    assert :ok = Definition.validate(saved.definition)
    [report, notes] = saved.definition["sections"]
    assert notes["classification"] == "restricted"
    assert [private] = notes["access"]

    assert private == %{
             "role" => "orientador",
             "scope" => "assigned_user",
             "assignment_key" => "acompanhamento",
             "read" => true,
             "edit_stages" => ["draft"]
           }

    assert Map.put(private, "edit_stages", []) in report["access"]

    assert [%{"role" => "reviewer", "scope" => "workflow_department"}] =
             notes["assignment"]["managers"]
  end
end
