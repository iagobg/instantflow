defmodule InstantflowWeb.PurchasingBuilderLiveTest do
  use InstantflowWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Instantflow.IdentityFixtures
  alias Instantflow.WorkflowCatalog.Templates

  test "a blank builder creates a budget, routes an approval, and changes its financial effect",
       %{conn: conn} do
    admin = staff_fixture()
    {:ok, draft} = Templates.new(admin, nil, "Compras do laboratório", "form")
    {:ok, editor, _} = live(login(conn, admin), ~p"/o/horizonte/modelos/#{draft.id}")

    editor |> element("#new-budget-binding") |> render_click()
    assert has_element?(editor, "#item_type option[value=budget][selected]")

    editor
    |> form("#template-item-form", item: %{key: "materials", label: "Materiais"})
    |> render_submit()

    assert has_element?(editor, "#mapping-budget-materials")
    refute has_element?(editor, "#mapping-department-materials")

    editor
    |> form("#authoring-picker", picker: %{collection: "fields", section: "request"})
    |> render_submit()

    editor
    |> form("#template-item-form",
      item: %{key: "cost", label: "Custo do pedido", type: "money", currency: "BRL"}
    )
    |> render_submit()

    editor |> element("#edit-transitions-root-complete") |> render_click()
    refute has_element?(editor, "#item_amount_field")

    editor
    |> form("#template-item-form", item: %{finance_operation: "reserve"})
    |> render_change()

    assert has_element?(editor, "#item_finance_sensitive[checked][disabled]")
    assert has_element?(editor, "#item_amount_field option[value='request.cost']")
    refute has_element?(editor, "#item_amount_field option[value='request.summary']")
    refute has_element?(editor, "#item_received_field")
    assert has_element?(editor, "#item_account_binding option[value='materials']")

    editor
    |> form("#template-item-form",
      item: %{
        account_binding: "materials",
        amount_field: "request.cost",
        department_roles: [""],
        fixed_department_actors: ["reviewer:responsible"],
        department_binding: "responsible"
      }
    )
    |> render_submit()

    {:ok, saved} = Templates.get(admin, draft.id)
    [edge] = saved.definition["transitions"]

    assert edge["finance"] == %{
             "operation" => "reserve",
             "account_binding" => "materials",
             "amount_field" => "request.cost"
           }

    assert edge["finance_sensitive"]

    assert edge["actors"] == [
             %{
               "scope" => "workflow_department",
               "role" => "reviewer",
               "department_binding" => "responsible"
             }
           ]

    assert edge["department_binding"] == "responsible"

    editor
    |> form("#template-item-form", item: %{finance_operation: "release"})
    |> render_change()

    refute has_element?(editor, "#item_amount_field")
    editor |> form("#template-item-form") |> render_submit()
    {:ok, revised} = Templates.get(admin, draft.id)

    assert hd(revised.definition["transitions"])["finance"] == %{
             "operation" => "release",
             "account_binding" => "materials"
           }

    editor |> form("#template-item-form", item: %{finance_operation: ""}) |> render_submit()
    {:ok, ordinary} = Templates.get(admin, draft.id)
    refute Map.has_key?(hd(ordinary.definition["transitions"]), "finance")
  end
end
