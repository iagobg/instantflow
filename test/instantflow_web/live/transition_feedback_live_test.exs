defmodule InstantflowWeb.TransitionFeedbackLiveTest do
  use InstantflowWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Instantflow.IdentityFixtures, only: [login: 2]
  alias Instantflow.{EnrollmentFixtures, WorkflowCatalog, WorkflowFixtures}

  test "case, board and delivery remedies use the prerequisites visible on each staff surface" do
    f = WorkflowFixtures.workflow_fixture()
    id = WorkflowFixtures.create_ticket(f)

    {:ok, board, _} =
      live(login(build_conn(), f.requester), ~p"/o/horizonte/processos/#{f.version.workflow_id}")

    board |> element("#board-action-#{id}") |> render_click()
    board |> form("#board-review-form", board_review: %{edge: "submit"}) |> render_submit()
    assert has_element?(board, "#board-review-notice", "Preencha e salve")
    assert has_element?(board, "#board-review-notice", "Resumo")

    {:ok, _} = WorkflowFixtures.save(f.requester, id, %{"summary" => "Exemplo"})
    {:ok, detail, _} = live(login(build_conn(), f.requester), ~p"/o/horizonte/solicitacoes/#{id}")

    detail |> element("#review-submit") |> render_click()

    detail
    |> form("#transition-form", action: %{reason: ""})
    |> render_submit(%{"transition" => "submit"})

    assert has_element?(detail, "#flash-error", "Justificativa")

    render_hook(board, "reconcile", %{})
    board |> element("#board-action-#{id}") |> render_click()
    board |> form("#board-review-form", board_review: %{edge: "submit"}) |> render_submit()
    assert has_element?(board, "#board-review-notice", "Uma condição")
    refute has_element?(board, "#board-review-notice", "Justificativa")

    {:ok, _} = WorkflowFixtures.save(f.requester, id, WorkflowFixtures.values())
    {:ok, _} = WorkflowFixtures.transition(f.requester, id, "submit")
    {:ok, review, _} = live(login(build_conn(), f.reviewer), ~p"/o/horizonte/solicitacoes/#{id}")

    review |> element("#review-approve") |> render_click()

    review
    |> form("#transition-form", action: %{reason: ""})
    |> render_submit(%{"transition" => "approve"})

    assert has_element?(review, "#flash-error", "Notificação simulada")
  end

  test "a family sees quarantine ownership and the missing authorized document; a narrower portal gets a neutral response" do
    f = EnrollmentFixtures.enrollment_fixture()

    definition =
      update_in(f.version.definition, ["transitions"], fn edges ->
        Enum.map(edges, fn
          %{"key" => "submit"} = edge ->
            Map.put(edge, "guard", %{
              "op" => "attachment_ready",
              "field" => "application.document"
            })

          edge ->
            edge
        end)
      end)

    family = Enum.find(definition["interface"]["pages"], &(&1["key"] == "family_portal"))

    masked =
      family
      |> Map.put("key", "restricted")
      |> Map.put("label", "Acompanhamento")
      |> put_in(["participant", "documents"], [])

    definition = update_in(definition, ["interface", "pages"], &(&1 ++ [masked]))

    {:ok, pin} =
      WorkflowCatalog.publish(f.admin, definition, f.version.bindings, f.version.number)

    row = EnrollmentFixtures.create_record(f.admin, pin.workflow_id)
    EnrollmentFixtures.link(f.admin, f.parent, row.id)
    values = EnrollmentFixtures.parent_values(nil) |> Map.delete("document")
    {:ok, _} = EnrollmentFixtures.staff_save(f.parent, row.id, "application", values)

    detail_path =
      ~p"/o/horizonte/processos/#{pin.workflow_id}/participacao/family_portal/registros/#{row.id}"

    {:ok, portal, _} = live(login(build_conn(), f.parent), detail_path)
    portal |> form("#actions-submit") |> render_submit()
    assert has_element?(portal, "#flash-error", "Envie um arquivo para “Documento fictício”")

    {:ok, doc} =
      EnrollmentFixtures.upload(f.parent, row.id, "prova.pdf", EnrollmentFixtures.pdf())

    {:ok, _} =
      EnrollmentFixtures.staff_save(
        f.parent,
        row.id,
        "application",
        Map.put(values, "document", doc.object_key)
      )

    render_hook(portal, "reconcile", %{})
    assert has_element?(portal, "#participant-documents", "Em quarentena")
    assert has_element?(portal, "#participant-documents", "equipe responsável")
    portal |> form("#actions-submit") |> render_submit()
    assert has_element?(portal, "#flash-error", "Aguarde a conferência")

    {:ok, restricted, _} =
      live(
        login(build_conn(), f.parent),
        ~p"/o/horizonte/processos/#{pin.workflow_id}/participacao/restricted"
      )

    restricted |> element("#board-action-#{row.id}") |> render_click()
    restricted |> form("#board-review-form") |> render_submit()
    assert has_element?(restricted, "#board-review-notice", "Uma condição")
    refute has_element?(restricted, "#board-review-notice", "quarentena")
    refute has_element?(restricted, "#board-review-notice", "Documento fictício")
    {:ok, staff, _} = live(login(build_conn(), f.admin), ~p"/o/horizonte/solicitacoes/#{row.id}")
    assert has_element?(staff, "#private-documents", "registre se ele pode ser liberado")
  end
end
