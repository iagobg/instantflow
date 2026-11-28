defmodule InstantflowWeb.ProjectionDisplayTest do
  use Instantflow.DataCase, async: true

  alias Instantflow.{Presentation, WorkflowCatalog, WorkflowFixtures}
  alias Instantflow.WorkflowCatalog.Views
  alias InstantflowWeb.ProjectionDisplay

  test "historical rows keep the units from their own published field" do
    f = WorkflowFixtures.workflow_fixture()

    money = %{
      "key" => "cost",
      "type" => "money",
      "currency" => "BRL",
      "label" => "Custo em centavos (BRL)"
    }

    integer = %{"key" => "cost", "type" => "integer", "label" => "Quantidade"}

    for {field, revision} <- [{money, 1}, {integer, 2}] do
      definition =
        f.definition
        |> update_in(["sections", Access.at(0), "fields"], &(&1 ++ [field]))
        |> put_in(["views", Access.at(0), "columns"], ["request.cost"])

      {:ok, version} = WorkflowCatalog.publish(f.admin, definition, f.bindings, revision)
      ticket = WorkflowFixtures.create_ticket(%{f | version: version})
      {:ok, _} = WorkflowFixtures.save(f.requester, ticket, %{"cost" => 4750})
    end

    result = Views.search(f.requester, f.version.workflow_id, "requests")
    assert [quantity_row, purchase_row] = result.rows
    assert [quantity, cost] = result.columns
    assert [%{value: 4750, type: "money", currency: "BRL"}] = purchase_row.cells
    assert cost.label == "Custo (BRL)"
    assert quantity.label == "Quantidade"
    assert ProjectionDisplay.cell(purchase_row, cost) == "R$ 47,50"
    assert ProjectionDisplay.cell(quantity_row, quantity) == "4750"
    assert ProjectionDisplay.cell(quantity_row, cost) == "—"
    assert ProjectionDisplay.cell(purchase_row, quantity) == "—"
  end

  test "only BRL read labels translate the legacy input-unit suffix" do
    field = %{"type" => "money", "currency" => "BRL", "label" => "Total (centavos)"}
    assert Presentation.read_label(field) == "Total (BRL)"

    assert Presentation.read_label(%{field | "label" => "Verba para material"}) ==
             "Verba para material"

    assert Presentation.read_label(%{field | "currency" => "USD"}) == "Total (centavos)"
    assert ProjectionDisplay.preview(%{type: "money", currency: "USD", value: 4750}) == "4750"
  end
end
