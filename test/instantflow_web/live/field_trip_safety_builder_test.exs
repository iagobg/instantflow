defmodule InstantflowWeb.FieldTripSafetyBuilderTest do
  use InstantflowWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Instantflow.IdentityFixtures

  alias Instantflow.WorkflowCatalog.{Authoring, Definition, Templates}
  alias Instantflow.WorkflowRuntime.Guards

  test "a blank builder can require a recorded yes before approving", %{conn: conn} do
    admin = staff_fixture()
    {:ok, draft} = Templates.new(admin, nil, "Vistoria de segurança", "form")
    {:ok, editor, _} = live(login(conn, admin), ~p"/o/horizonte/modelos/#{draft.id}")

    editor |> element("#edit-transitions-root-complete") |> render_click()
    editor |> form("#template-item-form", item: %{guard_op: "boolean_equals"}) |> render_change()
    assert has_element?(editor, "#transition-condition p")
    refute has_element?(editor, "#item_guard_field option[value='request.summary']")

    editor
    |> form("#authoring-picker", picker: %{collection: "fields", section: "request"})
    |> render_submit()

    editor
    |> form("#template-item-form",
      item: %{key: "checked", label: "Segurança verificada", type: "boolean"}
    )
    |> render_submit()

    editor |> element("#edit-transitions-root-complete") |> render_click()

    editor |> form("#template-item-form", item: %{guard_op: "boolean_equals"}) |> render_change()
    assert has_element?(editor, "#item_guard_field option[value='request.checked']")
    refute has_element?(editor, "#item_guard_json")
    refute has_element?(editor, "#item_guard_value")

    editor
    |> form("#template-item-form", item: %{guard_field: "request.checked", guard_boolean: "true"})
    |> render_submit()

    assert has_element?(editor, "#item_guard_op option[value=boolean_equals][selected]")
    assert has_element?(editor, "#item_guard_boolean option[value=true][selected]")
    {:ok, saved} = Templates.get(admin, draft.id)
    [edge] = saved.definition["transitions"]
    fields = Definition.fields(saved.definition)
    assert :ok = Definition.validate(saved.definition)
    assert Guards.pass?(edge["guard"], %{"request.checked" => true}, fields, [])
    refute Guards.pass?(edge["guard"], %{"request.checked" => false}, fields, [])
    refute Guards.pass?(edge["guard"], %{}, fields, [])
  end

  test "school safety guards reopen with their typed answer and keep the budget posting" do
    d = Templates.starter("trip", "Passeio", "field_trip")
    safety = Enum.find(d["transitions"], &(&1["key"] == "approve"))
    form = Authoring.form(safety, d)
    assert Ecto.Changeset.get_field(form, :guard_op) == "boolean_equals"
    assert Ecto.Changeset.get_field(form, :guard_boolean) == "true"

    {:ok, d} = Authoring.change(d, "transitions", nil, "approve", %{"guard_boolean" => "false"})
    updated = Enum.find(d["transitions"], &(&1["key"] == "approve"))
    assert updated["guard"] == %{safety["guard"] | "value" => false}
    assert updated["finance"] == safety["finance"]
    assert Ecto.Changeset.get_field(Authoring.form(updated, d), :guard_boolean) == "false"

    for invalid <- [%{"guard_field" => "request.quantity"}, %{"guard_boolean" => "maybe"}] do
      assert {:error, :invalid_control} =
               Authoring.change(d, "transitions", nil, "approve", invalid)
    end

    custom_guard = %{
      "op" => "any",
      "args" => [safety["guard"], %{"op" => "present", "field" => "order.reference"}]
    }

    d =
      update_in(
        d,
        ["transitions", Access.filter(&(&1["key"] == "approve"))],
        &Map.put(&1, "guard", custom_guard)
      )

    {:ok, renamed} = Authoring.change(d, "transitions", nil, "approve", %{"label" => "Autorizar"})
    assert Enum.find(renamed["transitions"], &(&1["key"] == "approve"))["guard"] == custom_guard
  end
end
