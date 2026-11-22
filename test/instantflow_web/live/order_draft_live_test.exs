defmodule InstantflowWeb.OrderDraftLiveTest do
  use InstantflowWeb.ConnCase
  import Phoenix.LiveViewTest
  import Instantflow.IdentityFixtures
  import Instantflow.OperationsFixtures

  alias Instantflow.Operations

  test "reload reviews the visit, operator and current price, then an uncertain registration recovers exactly once" do
    f = operations_fixture()
    workflow = Operations.default_workflow(f.actor)
    id = open_visit(f)
    view = visit(f.actor, workflow, id)
    token = add_soup(view, f)
    refute token =~ "Sem sal"

    {:ok, _} =
      operation(f.actor, "save_product", %{
        "id" => f.soup,
        "revision" => item(f.actor, f.soup)["product_revision"],
        "name" => "Sopa",
        "category" => "Entradas",
        "destination" => "Balcão",
        "price" => 3000
      })

    other = visit(f.actor, workflow, id)
    render_hook(other, "inspect-order-draft", %{"token" => token})
    assert has_element?(other, "#order-draft-review", "R$ 30,00")
    assert has_element?(other, "#order-draft-review", "Mesa 08")
    assert has_element?(other, "#order-draft-review", "Sem sal")
    assert has_element?(other, "#cart-total", "R$ 0,00")
    assert Operations.visit(f.actor, id).batches == []

    other |> element("#restore-order-draft") |> render_click()
    assert has_element?(other, "#cart-total", "R$ 60,00")
    assert_push_event(other, "order-draft-store", %{token: restored})
    other |> form("#submit-batch-form") |> render_submit()
    last = visit(f.actor, workflow, id)
    render_hook(last, "inspect-order-draft", %{"token" => restored})
    refute has_element?(last, "#order-draft-review")
    assert_push_event(last, "order-draft-store", %{token: nil})
    assert has_element?(last, "#cart-total", "R$ 0,00")
    assert [%{destination: "Balcão"}] = Operations.visit(f.actor, id).batches
  end

  test "another operator or visit cannot recover protected notes; an expired token is discarded" do
    f = operations_fixture()
    workflow = Operations.default_workflow(f.actor)
    id = open_visit(f)
    view = visit(f.actor, workflow, id)
    token = add_soup(view, f)
    other = visit(staff_fixture(), workflow, id)
    render_hook(other, "inspect-order-draft", %{"token" => token})
    refute has_element?(other, "#order-draft-review")
    assert_push_event(other, "order-draft-store", %{token: nil})

    {:ok, %{"id" => second_resource}} = operation(f.actor, "add_resource", %{"name" => "Mesa 09"})
    second = open_visit(%{f | resource: second_resource})
    separate = visit(f.actor, workflow, second)
    render_hook(separate, "inspect-order-draft", %{"token" => token})
    refute has_element?(separate, "#order-draft-review")

    {:ok, payload} = Phoenix.Token.decrypt(InstantflowWeb.Endpoint, "unsent-order-v1", token)

    expired =
      Phoenix.Token.encrypt(InstantflowWeb.Endpoint, "unsent-order-v1", payload,
        signed_at: System.system_time(:second) - 14401
      )

    same = visit(f.actor, workflow, id)
    render_hook(same, "inspect-order-draft", %{"token" => expired})
    refute has_element?(same, "#order-draft-review")
    assert_push_event(same, "order-draft-store", %{token: nil})
  end

  defp visit(actor, workflow, id) do
    {:ok, view, _} =
      live(
        login(build_conn(), actor),
        ~p"/o/#{actor.organization.slug}/processos/#{workflow}/p/overview/atendimentos/#{id}"
      )

    view
  end

  defp add_soup(view, f) do
    view
    |> form("#add-item-form", item: %{quantity: "2", notes: "Sem sal"})
    |> render_submit(%{
      "item" => %{
        "product_id" => to_string(f.soup),
        "product_revision" => to_string(item(f.actor, f.soup)["product_revision"])
      }
    })

    assert_push_event(view, "order-draft-store", %{token: token})
    token
  end
end
