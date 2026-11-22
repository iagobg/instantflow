defmodule InstantflowWeb.ProcessBoardSearchLiveTest do
  use InstantflowWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Instantflow.IdentityFixtures
  import Instantflow.WorkflowFixtures
  alias Instantflow.WorkflowCatalog

  test "find a historical table ticket, open its board page, and restore the search from detail",
       %{conn: conn} do
    f = workflow_fixture()
    old = create_ticket(f)
    assert {:ok, _} = save(f.requester, old, Map.put(values(), "summary", "Compra de arquivo"))
    for _ <- 1..11, do: create_ticket(f)

    board = %{
      "key" => "novas_compras",
      "label" => "Compras",
      "type" => "board",
      "columns" => ["stage", "request.summary"]
    }

    definition =
      f.definition
      |> Map.put("views", [board])
      |> put_in(["stages", Access.at(0), "label"], "Abertura atual")

    assert {:ok, current} = WorkflowCatalog.publish(f.admin, definition, f.bindings, 1)
    create_ticket(%{f | version: current})
    conn = login(conn, f.requester)
    {:ok, view, _} = live(conn, ~p"/o/horizonte/processos/#{current.workflow_id}")

    assert has_element?(view, "#board-version[data-version-id='#{current.id}']")
    assert has_element?(view, "#record_filter_version_id option[value='#{f.version.id}']")
    refute has_element?(view, "#open-process-record-#{old}")

    view
    |> form("#board-ticket-search-form", ticket_search: %{query: "arquivo"})
    |> render_submit()

    assert has_element?(view, "#locate-ticket-#{old}", "Compra de arquivo")
    view |> element("#locate-ticket-#{old}") |> render_click()
    assert has_element?(view, "#board-version[data-version-id='#{f.version.id}']")
    assert has_element?(view, "#board-column-draft #open-process-record-#{old}")
    assert has_element?(view, "#board-previous-draft:not([disabled])")
    assert_push_event(view, "board-focus-ticket", %{id: id})
    assert id == to_string(old)

    {:ok, record, _} =
      view |> element("#open-process-record-#{old}") |> render_click() |> follow_redirect(conn)

    {:ok, restored, _} =
      record |> element("#record-back-process") |> render_click() |> follow_redirect(conn)

    assert has_element?(restored, "#board-version[data-version-id='#{f.version.id}']")
    assert has_element?(restored, "#ticket_search_query[value='arquivo']")
    assert has_element?(restored, "#open-process-record-#{old}")

    restored
    |> form("#board-ticket-search-form", ticket_search: %{query: "sem-correspondência"})
    |> render_submit()

    assert has_element?(restored, "#board-ticket-search-empty")
    refute has_element?(restored, "#locate-ticket-#{old}")
    restored |> element("#clear-ticket-search") |> render_click()
    refute has_element?(restored, "#board-ticket-search-empty")
    assert has_element?(restored, "#open-process-record-#{old}")
  end
end
