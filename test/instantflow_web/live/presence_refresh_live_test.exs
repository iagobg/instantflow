defmodule InstantflowWeb.PresenceRefreshLiveTest do
  use InstantflowWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import Instantflow.IdentityFixtures
  import Instantflow.CollaborationFixtures
  import Instantflow.WorkflowFixtures
  alias Instantflow.{Access, Repo, WorkflowRuntime}
  alias Instantflow.Diagnostics.QueryProbe

  test "discard clears only the tab that stopped editing", %{conn: conn} do
    f = collaborative_fixture()
    id = create_ticket(f)
    path = ~p"/o/horizonte/solicitacoes/#{id}"
    {:ok, viewer, _} = live(login(conn, f.requester), path)
    {:ok, first, _} = live(login(conn, f.reviewer), path)
    {:ok, second, _} = live(login(conn, f.reviewer), path)

    for tab <- [first, second] do
      tab |> form("#section-form-notes", section: %{summary: "Em edição"}) |> render_change()
    end

    render_hook(viewer, "heartbeat", %{})
    assert has_element?(viewer, "#editing-summary-notes", "está editando")
    first |> element("#sections button[phx-click=discard][phx-value-key=notes]") |> render_click()
    render_hook(viewer, "heartbeat", %{})
    assert has_element?(viewer, "#editing-summary-notes")

    second
    |> element("#sections button[phx-click=discard][phx-value-key=notes]")
    |> render_click()

    render_hook(viewer, "heartbeat", %{})
    refute has_element?(viewer, "#editing-summary-notes")
  end

  test "case and section notices follow real edits, stay scoped, and clear without discarding an idle draft",
       %{conn: conn} do
    f = collaborative_fixture()
    id = create_ticket(f)
    {:ok, _} = Access.grant(f.admin, f.reviewer.id, f.reviewer.department_id, "finance")
    path = ~p"/o/horizonte/solicitacoes/#{id}"
    {:ok, viewer, _} = live(login(conn, f.requester), path)
    {:ok, editor, _} = live(login(conn, f.reviewer), path)
    refute has_element?(viewer, "#case-editing-presence a")

    editor |> form("#section-form-finance", section: %{summary: "Privado"}) |> render_change()
    render_hook(viewer, "heartbeat", %{})
    refute has_element?(viewer, "#case-editing-presence a")

    editor |> form("#section-form-notes", section: %{summary: "Primeira nota"}) |> render_change()
    render_hook(viewer, "heartbeat", %{})

    assert has_element?(
             viewer,
             "#editing-summary-notes a[href='#section-heading-notes']",
             "Notas da equipe"
           )

    assert has_element?(viewer, "#peer-editing-notes", f.reviewer.user.name)
    refute has_element?(editor, "#editing-summary-notes")

    timer = :sys.get_state(editor.pid).socket.assigns.activity_timer
    editor |> form("#section-form-notes", section: %{summary: "Nota revisada"}) |> render_change()
    send(editor.pid, {:timeout, timer, :editing_idle})
    current_timer = :sys.get_state(editor.pid).socket.assigns.activity_timer
    assert is_reference(current_timer)
    send(editor.pid, {:timeout, current_timer, :editing_idle})
    render_hook(editor, "heartbeat", %{})
    render_hook(viewer, "heartbeat", %{})
    refute has_element?(viewer, "#editing-summary-notes")
    assert has_element?(editor, "#section-form-notes input[value='Nota revisada']")

    editor |> form("#section-form-notes", section: %{summary: "Nota final"}) |> render_change()
    editor |> form("#section-form-notes") |> render_submit()
    render_hook(viewer, "heartbeat", %{})
    refute has_element?(viewer, "#editing-summary-notes")
  end

  test "unchanged heartbeat avoids history; missed record updates still reconcile drafts", %{
    conn: conn
  } do
    f = collaborative_fixture()
    id = create_ticket(f)
    {:ok, view, _} = live(login(conn, f.requester), ~p"/o/horizonte/solicitacoes/#{id}")
    {_, idle} = QueryProbe.capture(fn -> render_hook(view, "heartbeat", %{}) end, scope: :all)
    assert idle.groups.history.statements == 0
    assert idle.groups.documents.statements == 0
    assert has_element?(view, "#section-form-request")

    view |> form("#section-form-notes", section: %{summary: "Keep draft"}) |> render_change()
    {:ok, current} = WorkflowRuntime.get(f.reviewer, id)

    assert {:ok, _} =
             WorkflowRuntime.command(f.reviewer, section_command(current, "request", values()))

    # Workers are disabled: no delivery is needed to discover the new revision.
    render_hook(view, "heartbeat", %{})
    assert has_element?(view, "#section-form-notes input[value='Keep draft']")
    assert has_element?(view, "#section-form-request input[value='Material para atividade']")
    assert has_element?(view, "#review-request")
  end

  test "heartbeat clears a revoked draft even when its permission broadcast is lost", %{
    conn: conn
  } do
    f = collaborative_fixture()
    id = create_ticket(f)
    {:ok, {_, grant}} = Access.grant(f.admin, f.reviewer.id, f.reviewer.department_id, "finance")
    {:ok, view, _} = live(login(conn, f.reviewer), ~p"/o/horizonte/solicitacoes/#{id}")
    view |> form("#section-form-finance", section: %{summary: "Private draft"}) |> render_change()

    view
    |> form("#section-form-notes", section: %{summary: "Keep public draft"})
    |> render_change()

    Repo.delete!(grant)
    render_hook(view, "heartbeat", %{})
    refute has_element?(view, "#section-form-finance")
    assert has_element?(view, "#section-form-notes input[value='Keep public draft']")
  end

  test "a draft event cannot retain a section whose edit grant disappeared", %{conn: conn} do
    f = collaborative_fixture()
    id = create_ticket(f)
    {:ok, {_, grant}} = Access.grant(f.admin, f.reviewer.id, f.reviewer.department_id, "finance")
    {:ok, view, _} = live(login(conn, f.reviewer), ~p"/o/horizonte/solicitacoes/#{id}")
    Repo.delete!(grant)
    view |> form("#section-form-finance", section: %{summary: "Stale edit"}) |> render_change()
    refute has_element?(view, "#section-form-finance")
    refute Map.has_key?(:sys.get_state(view.pid).socket.assigns.editors, "finance")
  end
end
