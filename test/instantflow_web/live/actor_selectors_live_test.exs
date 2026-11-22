defmodule InstantflowWeb.ActorSelectorsLiveTest do
  use InstantflowWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Instantflow.IdentityFixtures
  alias Instantflow.WorkflowCatalog.Templates

  test "incident assignment managers and section readers share choices with distinct scopes", %{
    conn: conn
  } do
    admin = staff_fixture()
    {:ok, draft} = Templates.new(admin, nil, "Ocorrências", "incident")
    {:ok, editor, _} = live(login(conn, admin), ~p"/o/horizonte/modelos/#{draft.id}")

    editor |> element("#edit-sections-root-support") |> render_click()

    assert has_element?(
             editor,
             "#item_assignment_managers option[value='dean:dean_department'][selected]"
           )

    assert has_element?(editor, "#item_assignment_managers option[value='dean:']")
    assert has_element?(editor, "#item_assignee_role option[value=counselor][selected]")

    assert has_element?(
             editor,
             "#item_assignee_department option[value=support_department][selected]"
           )

    editor |> element("#edit-access-support-counselor-assigned_user") |> render_click()

    assert has_element?(
             editor,
             "#section-access-permissions #item_role option[value=counselor][selected]"
           )

    assert has_element?(editor, "#item_assignment_key[required] option[value=support][selected]")
    refute has_element?(editor, "#item_department_binding")
    refute has_element?(editor, "#item_scope option[value=guardian]")

    editor
    |> form("#template-item-form", item: %{scope: "workflow_department"})
    |> render_change()

    assert has_element?(
             editor,
             "#item_department_binding[required] option[value=dean_department]"
           )

    refute has_element?(editor, "#item_assignment_key")

    editor
    |> form("#template-item-form", item: %{scope: "assigned_department"})
    |> render_change()

    refute has_element?(editor, "#item_department_binding")
  end

  test "an enrollment transition retains and displays its verified family actor", %{conn: conn} do
    admin = staff_fixture()
    {:ok, draft} = Templates.new(admin, nil, "Matrícula", "enrollment")
    {:ok, editor, _} = live(login(conn, admin), ~p"/o/horizonte/modelos/#{draft.id}")
    editor |> element("#edit-transitions-root-resubmit") |> render_click()

    assert has_element?(editor, "#transition-retained-actors li", "Família verificada")
    refute has_element?(editor, "#transition-permissions option[selected]")
    assert has_element?(editor, "#item_department_binding option[value=admissions_department]")

    editor |> form("#template-item-form") |> render_submit()
    assert has_element?(editor, "#transition-retained-actors li", "Família verificada")
    {:ok, saved} = Templates.get(admin, draft.id)
    transition = Enum.find(saved.definition["transitions"], &(&1["key"] == "resubmit"))

    assert transition["actors"] == [
             %{"role" => "guardian", "scope" => "participant", "relationship" => "family"}
           ]
  end
end
