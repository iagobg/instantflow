defmodule InstantflowWeb.EnrollmentLiveTest do
  use InstantflowWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Instantflow.EnrollmentFixtures
  import Instantflow.IdentityFixtures, only: [login: 2]
  alias Instantflow.PrivateDocuments

  defp portal_path(f, id),
    do:
      ~p"/o/#{f.parent.organization.slug}/processos/#{f.version.workflow_id}/participacao/family_portal/registros/#{id}"

  test "generated family page uploads quarantined evidence, saves and submits only public fields",
       %{conn: conn} do
    f = enrollment_fixture()
    {:ok, view, _} = live(login(conn, f.parent), portal_path(f, f.enrollment.id))
    assert has_element?(view, "#participant-record")
    refute has_element?(view, "#history")
    refute has_element?(view, "#assignment-form-support")
    refute has_element?(view, "[id='participant-field-placement.assessment']")

    for {key, value} <- Map.drop(parent_values(nil), ["document"]) do
      view
      |> form("[id='participant-field-application.#{key}']", field: %{value: value})
      |> render_submit()
    end

    file =
      file_input(view, "#participant-upload", :document, [
        %{name: "documento.pdf", content: pdf(), type: "application/pdf"}
      ])

    assert render_upload(file, "documento.pdf", 50)
    view |> form("#participant-upload") |> render_submit()
    assert has_element?(view, "#flash-error", "Aguarde o carregamento")
    assert PrivateDocuments.list(f.parent, f.enrollment.id) == []
    assert render_upload(file, "documento.pdf", 50)
    view |> form("#participant-upload") |> render_submit()
    [doc] = PrivateDocuments.list(f.parent, f.enrollment.id)
    assert has_element?(view, "#participant-documents #documents-#{doc.id}")
    refute has_element?(view, "#participant-download-#{doc.id}")
    view |> form("#actions-submit") |> render_submit()
    refute has_element?(view, "#participant-action-submit")
    assert {:ok, _} = PrivateDocuments.review(f.admin, doc.object_key, true)
    send(view.pid, :reconcile)
    assert has_element?(view, "#participant-download-#{doc.id}")
  end

  test "a family sees its instruction, saves a correction, then explicitly sends the enrollment back",
       %{conn: conn} do
    f = enrollment_fixture()
    id = f.enrollment.id
    {:ok, doc} = upload(f.parent, id, "matricula.pdf", pdf())
    {:ok, _} = parent_save(f, parent_values(doc.object_key))
    {:ok, _} = parent_submit(f)
    {:ok, family, _} = live(login(conn, f.parent), portal_path(f, id))

    command =
      Instantflow.WorkflowFixtures.transition_command(
        f.admin,
        id,
        "correct",
        "Observação interna da Secretaria"
      )

    {:ok, _} =
      Instantflow.WorkflowRuntime.command(
        f.admin,
        Map.put(command, "family_instruction", "Altere o ano/série para 7º ano.")
      )

    send(family.pid, :reconcile)

    assert has_element?(
             family,
             "#family-correction-instruction",
             "Altere o ano/série para 7º ano."
           )

    refute has_element?(family, "#participant-record", "Observação interna")
    assert has_element?(family, "#participant-correction #participant-action-resubmit")
    refute has_element?(family, "#participant-correction-saved")

    board_path = ~p"/o/horizonte/processos/#{f.version.workflow_id}/participacao/family_portal"
    {:ok, board, _} = live(login(build_conn(), f.parent), board_path)
    board |> element("#board-action-#{id}") |> render_click()
    assert has_element?(board, "#board-family-correction", "Altere o ano/série para 7º ano.")
    refute has_element?(board, "#board-review-panel", "Observação interna")
    assert has_element?(board, "#board-review-handoff", "Abrir matrícula para corrigir")

    year = "[id='participant-field-application.school_year']"
    family |> form(year, field: %{value: "7º ano"}) |> render_change()
    assert has_element?(family, "#participant-correction #participant-action-controls[disabled]")
    family |> form(year) |> render_submit()

    assert has_element?(
             family,
             "#participant-correction-saved",
             "Alteração salva. Reenvie a matrícula"
           )

    assert has_element?(family, "#participant-status", "Correção")
    refute has_element?(family, "#participant-correction-sent")
    refute has_element?(family, "#participant-action-controls[disabled]")

    replacement =
      file_input(family, "#participant-upload", :document, [
        %{name: "corrigido.pdf", content: pdf(), type: "application/pdf", last_modified: 2}
      ])

    render_upload(replacement, "corrigido.pdf")
    assert has_element?(family, "#participant-file-pending")
    assert has_element?(family, "#participant-action-controls[disabled]")
    {:ok, pending} = portal(f)

    render_submit(family, "transition", %{
      "action" => %{"edge" => "resubmit", "revision" => pending.revision}
    })

    assert has_element?(family, "#participant-status", "Correção")
    family |> form("#participant-upload") |> render_submit()
    assert has_element?(family, "#participant-documents", "corrigido.pdf")
    assert has_element?(family, "#participant-document-saved", "Documento anexado")
    assert has_element?(family, "#participant-correction-saved", "Reenvie a matrícula")
    refute has_element?(family, "#participant-action-controls[disabled]")

    family |> form("#actions-resubmit") |> render_submit()

    assert has_element?(
             family,
             "#participant-correction-sent",
             "Matrícula reenviada. A Secretaria vai revisar os documentos."
           )

    assert has_element?(family, "#participant-status", "Verificação de documentos")
    assert has_element?(family, "#participant-fields", "7º ano")
    refute has_element?(family, "#participant-correction")
    refute has_element?(family, "#participant-action-resubmit")

    next =
      Instantflow.WorkflowFixtures.transition_command(
        f.admin,
        id,
        "correct",
        "Segunda nota interna"
      )

    {:ok, _} =
      Instantflow.WorkflowRuntime.command(
        f.admin,
        Map.put(next, "family_instruction", "Envie uma nova cópia.")
      )

    send(family.pid, :reconcile)
    assert has_element?(family, "#family-correction-instruction", "Envie uma nova cópia.")
    refute has_element?(family, "#participant-correction-sent")
    refute has_element?(family, "#participant-correction-saved")
    refute has_element?(family, "#participant-record", "Altere o ano/série")

    board |> render_hook("reconcile", %{})
    board |> element("#board-action-#{id}") |> render_click()
    board |> form("#board-review-form") |> render_submit()

    assert has_element?(
             board,
             "#flash-info",
             "Matrícula reenviada. A Secretaria vai revisar os documentos."
           )
  end

  test "relationship revocation clears the live page and its editable controls", %{conn: conn} do
    f = enrollment_fixture()
    {:ok, view, _} = live(login(conn, f.parent), portal_path(f, f.enrollment.id))
    assert has_element?(view, "[id='participant-field-application.student_name']")
    assert {:ok, _} = revoke(f)
    assert_redirect(view, "/o/horizonte/processos")
  end

  test "record navigation clears previous values and unrelated identities cannot open the page",
       %{conn: conn} do
    f = enrollment_fixture()
    second = create_record(f.admin, f.version.workflow_id)
    link(f.admin, f.parent, second.id)
    assert {:ok, _} = parent_save(f, %{"student_name" => "Nome do primeiro registro"})
    {:ok, view, _} = live(login(conn, f.parent), portal_path(f, f.enrollment.id))

    assert has_element?(
             view,
             "[id='participant-field-application.student_name'] input[value='Nome do primeiro registro']"
           )

    render_patch(view, portal_path(f, second.id))
    assert_redirect(view, portal_path(f, second.id))
    {:ok, next, _} = live(login(build_conn(), f.parent), portal_path(f, second.id))
    refute has_element?(next, "input[value='Nome do primeiro registro']")
    stranger = Instantflow.IdentityFixtures.staff_fixture("external")

    assert {:error, {:redirect, %{to: "/o/horizonte/processos"}}} =
             live(login(build_conn(), stranger), portal_path(f, f.enrollment.id))
  end

  test "ready direct downloads require current local family authority and private headers", %{
    conn: conn
  } do
    f = enrollment_fixture()
    {:ok, doc} = upload(f.parent, f.enrollment.id, "documento.pdf", pdf())
    target = ~p"/o/horizonte/documentos/#{doc.object_key}"
    assert login(conn, f.parent) |> get(target) |> response(404)
    assert {:ok, _} = PrivateDocuments.review(f.admin, doc.object_key, true)
    download = login(build_conn(), f.parent) |> get(target)
    assert response(download, 200) == pdf()
    assert get_resp_header(download, "cache-control") == ["private, no-store"]
    assert get_resp_header(download, "content-type") == ["application/octet-stream"]
    stranger = Instantflow.IdentityFixtures.staff_fixture("external")
    assert login(build_conn(), stranger) |> get(target) |> response(404)
    b = second_school(f)

    assert login(build_conn(), b.parent)
           |> get(~p"/o/#{b.parent.organization.slug}/documentos/#{doc.object_key}")
           |> response(404)

    assert {:ok, _} = revoke(f)
    assert login(build_conn(), f.parent) |> get(target) |> response(404)
  end
end
