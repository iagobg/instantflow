defmodule InstantflowWeb.StageBoardLiveTest do
  use InstantflowWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Instantflow.WorkflowFixtures
  import Instantflow.IdentityFixtures
  alias Instantflow.{Access, Delivery, Repo, WorkflowCatalog, WorkflowRuntime}
  alias Instantflow.FinanceFixtures

  test "ordered columns retain empty stages and page cards independently beyond the global first 25",
       %{conn: conn} do
    f = board_fixture()
    early = create_ticket(f)
    assert {:ok, _} = save(f.requester, early, values())
    assert {:ok, _} = transition(f.requester, early, "submit")

    drafts =
      for index <- 1..32 do
        id = create_ticket(f)
        assert {:ok, _} = save(f.requester, id, Map.put(values(), "summary", "Proposta #{index}"))
        id
      end

    {:ok, board, _} =
      live(login(conn, f.requester), ~p"/o/horizonte/processos/#{f.version.workflow_id}")

    assert has_element?(
             board,
             "#process-view-navigation #record_presentations-board",
             "Quadro de Acompanhamento"
           )

    refute has_element?(board, "#process-records-block #record-presentations")
    assert has_element?(board, "#process-records-block #create-process-record")
    assert has_element?(board, "#board-stage-picker #record_filter_stage")
    assert has_element?(board, "#board-stage-picker #filter-process-records[type=submit]")
    assert has_element?(board, "details#board-filter-details:not([open]) > summary")
    assert has_element?(board, "#board-filter-details #record_filter_query")

    assert has_element?(
             board,
             "#process-record-filters input[type=hidden][name='record_filter[version_id]']"
           )

    assert has_element?(board, "#board-filter-details #apply-board-filters[type=submit]")
    assert has_element?(board, "#board-version[data-version-id='#{f.version.id}']")
    assert has_element?(board, "#board-count-draft", "10 exibidos de 32")
    assert has_element?(board, "#board-count-draft [aria-hidden=true]", "10 de 32")
    refute has_element?(board, "#board-count-review [aria-hidden=true]")
    assert has_element?(board, "#board-column-draft .board-stage-count[aria-hidden=true]", "32")
    assert has_element?(board, "#board-column-draft[data-stage-tone]")

    assert has_element?(board, "#board-count-review", "1 exibidos de 1")
    assert has_element?(board, "#board-empty-approved")
    assert has_element?(board, "#board-column-review #open-process-record-#{early}")
    refute has_element?(board, "#board-column-draft #open-process-record-#{hd(drafts)}")
    for _ <- 1..3, do: board |> element("#board-next-draft") |> render_click()
    assert has_element?(board, "#board-count-draft", "2 exibidos de 32")
    assert has_element?(board, "#board-column-draft #open-process-record-#{hd(drafts)}")
    assert has_element?(board, "#board-column-review #open-process-record-#{early}")
    refute has_element?(board, "#process-record-pagination")

    assert has_element?(
             board,
             "#board-column-draft h5 #open-process-record-#{hd(drafts)}",
             "Proposta 1"
           )

    refute has_element?(board, "#board-column-draft .stage-board-card dt", "Etapa")

    board
    |> form("#process-record-filters",
      record_filter: %{fields: %{"request.summary" => "Proposta 1"}}
    )
    |> render_submit()

    assert has_element?(board, "#board-filter-details summary", "filtros ativos (1)")
    assert has_element?(board, "#board-count-draft", "1 exibidos de 1")
    assert has_element?(board, "#record_filter_stage option[value='draft']", "(1)")
    assert has_element?(board, "#record_filter_stage option[value='review']", "(0)")
    assert has_element?(board, "#board-empty-review")
    assert has_element?(board, "#open-process-record-#{hd(drafts)}")
    refute has_element?(board, "#open-process-record-#{early}")
  end

  test "other users' permitted transitions and corrections refresh both boards while denials cannot mutate",
       %{conn: conn} do
    f = FinanceFixtures.finance_fixture()
    id = FinanceFixtures.request(f)

    {:ok, board, _} =
      live(login(conn, f.requester), ~p"/o/horizonte/processos/#{f.version.workflow_id}")

    board |> element("#record_presentations-board") |> render_click()

    assert has_element?(
             board,
             "#record_presentations-board[aria-pressed='true']",
             "Quadro de Acompanhamento"
           )

    {:ok, peer, _} =
      live(
        login(Phoenix.ConnTest.build_conn(), f.finance),
        ~p"/o/horizonte/processos/#{f.version.workflow_id}"
      )

    peer |> element("#record_presentations-board") |> render_click()

    board
    |> form("#process-record-filters", record_filter: %{query: to_string(id)})
    |> render_submit()

    assert has_element?(board, "#board-column-finance #open-process-record-#{id}")
    {:ok, before} = WorkflowRuntime.get(f.requester, id)
    assert {:error, :forbidden} = transition(f.requester, id, "reserve")
    {:ok, unchanged} = WorkflowRuntime.get(f.requester, id)
    assert unchanged.ticket.revision == before.ticket.revision
    assert {:ok, _} = transition(f.finance, id, "reserve")
    Delivery.drain()

    for view <- [board, peer] do
      assert has_element?(view, "#board-column-purchase #open-process-record-#{id}")
      assert has_element?(view, "#board-empty-finance")
      assert has_element?(view, "#board-count-change[role=status]", "0 casos")
      assert has_element?(view, "#board-count-change[role=status]", "1 caso")
      refute has_element?(view, "#board-column-finance #open-process-record-#{id}")
    end

    assert has_element?(board, "#record_filter_query[value='#{id}']")
    assert {:ok, _} = transition(f.operations, id, "revise_purchase", "Rever proposta fictícia")
    Delivery.drain()

    for view <- [board, peer] do
      assert has_element?(view, "#board-column-draft #open-process-record-#{id}")
      assert has_element?(view, "#board-empty-purchase")
    end

    assert has_element?(board, "#record_filter_query[value='#{id}']")

    assert has_element?(
             board,
             "#board-column-draft #open-process-record-#{id}[href^='/o/horizonte/processos/#{f.version.workflow_id}/registros/#{id}']"
           )
  end

  test "version changes replace streams and publication does not silently switch an older selected board",
       %{conn: conn} do
    f = board_fixture()
    old = create_ticket(f)
    definition = put_in(f.definition, ["stages", Elixir.Access.at(0), "label"], "Recepção nova")
    {:ok, version} = WorkflowCatalog.publish(f.admin, definition, f.bindings, 2)
    current = create_ticket(%{f | version: version})

    {:ok, board, _} =
      live(login(conn, f.requester), ~p"/o/horizonte/processos/#{version.workflow_id}")

    assert has_element?(board, "#board-column-draft h4", "Recepção nova")
    assert has_element?(board, "#open-process-record-#{current}")
    refute has_element?(board, "#open-process-record-#{old}")

    board
    |> form("#process-record-filters",
      record_filter: %{version_id: to_string(f.version.id)}
    )
    |> render_submit()

    assert has_element?(
             board,
             "#board-version[data-version-id='#{f.version.id}']",
             "Publicação anterior"
           )

    assert has_element?(board, "#open-process-record-#{old}")
    refute has_element?(board, "#open-process-record-#{current}")
    refute has_element?(board, "#board-column-draft h4", "Recepção nova")
    assert {:ok, _} = WorkflowCatalog.publish(f.admin, definition, f.bindings, 3)
    assert has_element?(board, "#board-version[data-version-id='#{f.version.id}']")
    assert has_element?(board, "#open-process-record-#{old}")
    refute has_element?(board, "#open-process-record-#{current}")
  end

  test "empty published boards are available and revoked access removes cards and version metadata",
       %{conn: conn} do
    f = FinanceFixtures.finance_fixture()

    {:ok, board, _} =
      live(login(conn, f.requester), ~p"/o/horizonte/processos/#{f.version.workflow_id}")

    assert has_element?(board, "#board-empty-draft")
    assert has_element?(board, "#board-empty-complete")
    id = FinanceFixtures.request(f)
    Delivery.drain()
    assert has_element?(board, "#open-process-record-#{id}")
    grant = Repo.get_by!(Access.Grant, membership_id: f.requester.id, role: "teacher")
    assert {:ok, _} = Access.revoke(f.admin, grant.id)
    assert_redirect(board, ~p"/o/horizonte/processos")

    denied =
      Instantflow.WorkflowCatalog.Views.board(f.requester, f.version.workflow_id, "board", %{})

    assert denied.rows == [] and denied.version_options == [] and denied.version == nil
  end

  test "a late stage is reachable by paging and by applying its stage filter",
       %{conn: conn} do
    f = board_fixture()

    stages =
      for index <- 1..15,
          do: %{
            "key" => "stage#{index}",
            "label" => "Etapa #{index}",
            "initial" => index == 1,
            "terminal" => index == 15
          }

    prototype = hd(f.definition["transitions"])

    transitions =
      for index <- 1..14,
          do:
            Map.merge(prototype, %{
              "key" => "next#{index}",
              "from" => "stage#{index}",
              "to" => "stage#{index + 1}",
              "required_fields" => [],
              "actions" => []
            })

    definition =
      f.definition
      |> Map.put("stages", stages)
      |> Map.put("transitions", transitions)
      |> Map.update!("sections", fn sections ->
        Enum.map(sections, fn section ->
          Map.update!(section, "access", fn rules ->
            Enum.map(rules, &Map.put(&1, "edit_stages", []))
          end)
        end)
      end)

    {:ok, version} = WorkflowCatalog.publish(f.admin, definition, f.bindings, 2)
    id = create_ticket(%{f | version: version})

    {:ok, board, _} =
      live(login(conn, f.requester), ~p"/o/horizonte/processos/#{version.workflow_id}")

    assert has_element?(board, "#board-column-stage1 #open-process-record-#{id}")
    refute has_element?(board, "#board-column-stage11")

    for index <- 1..11 do
      assert {:ok, _} = transition(f.requester, id, "next#{index}")
    end

    other = create_ticket(%{f | version: version})

    board
    |> form("#process-record-filters", record_filter: %{stage: "stage12"})
    |> render_submit()

    assert has_element?(board, "#board-loaded-count", "1 exibidos de 1")

    assert has_element?(
             board,
             "#board-selected-stage12[tabindex='-1'][aria-describedby='board-count-stage12']"
           )

    refute has_element?(board, "[id^='board-count-'][aria-live]")
    assert has_element?(board, "#board-column-stage12 #open-process-record-#{id}")
    assert has_element?(board, "#record_filter_stage option[value='stage1']", "(1)")
    assert has_element?(board, "#record_filter_stage option[value='stage12'][selected]", "(1)")
    refute has_element?(board, "#board-column-pages")
    refute has_element?(board, "#open-process-record-#{other}")

    board
    |> form("#process-record-filters", record_filter: %{stage: "stage15"})
    |> render_submit()

    assert has_element?(board, "#board-empty-stage15")
    assert has_element?(board, "#board-loaded-count", "0 exibidos de 0")

    board |> form("#process-record-filters", record_filter: %{stage: ""}) |> render_submit()
    assert has_element?(board, "#board-column-stage1 #open-process-record-#{other}")
    assert has_element?(board, "#board-loaded-count", "1 exibidos de 2")
    board |> element("#board-columns-next") |> render_click()
    assert has_element?(board, "#board-empty-stage11")
    assert has_element?(board, "#board-empty-stage15")
    refute has_element?(board, "#board-column-stage1")
    assert has_element?(board, "#board-column-stage12 #open-process-record-#{id}")
    refute has_element?(board, "#open-process-record-#{other}")
    board |> element("#board-columns-previous") |> render_click()
    assert has_element?(board, "#board-column-stage1 #open-process-record-#{other}")
    refute has_element?(board, "#board-column-stage11")
  end

  test "authorized historical boards remain reachable when current role mappings remove workspace access",
       %{conn: conn} do
    f = FinanceFixtures.finance_fixture()
    id = FinanceFixtures.request(f)
    new_bindings = put_in(f.version.bindings, ["roles", "requester"], ["it"])
    {:ok, _} = WorkflowCatalog.publish(f.admin, f.version.definition, new_bindings, 1)
    assert Instantflow.WorkflowCatalog.Workspaces.get(f.requester, f.version.workflow_id) == nil

    {:ok, board, _} =
      live(login(conn, f.requester), ~p"/o/horizonte/processos/#{f.version.workflow_id}")

    board |> element("#record_presentations-board") |> render_click()

    assert has_element?(
             board,
             "#board-version[data-version-id='#{f.version.id}']",
             "Publicação anterior"
           )

    assert has_element?(board, "#board-column-finance #open-process-record-#{id}")
    refute has_element?(board, "#create-process-record")
    refute has_element?(board, "#process-flow-link")
  end

  test "the global board chooser opens the shared version-aware process board", %{conn: conn} do
    f = board_fixture()
    id = create_ticket(f)
    conn = login(conn, f.requester)
    {:ok, requests, _} = live(conn, ~p"/o/horizonte/solicitacoes")

    requests
    |> element("#queue-view-#{f.version.workflow_id}-board")
    |> render_click()

    assert_redirect(requests, ~p"/o/horizonte/processos/#{f.version.workflow_id}?view=board")
    {:ok, board, _} = live(conn, ~p"/o/horizonte/processos/#{f.version.workflow_id}?view=board")
    assert has_element?(board, "#board-column-draft #open-process-record-#{id}")
    refute has_element?(board, "#configured-board-rows")
  end

  test "a historical board retains its filters and second card page through record and flow", %{
    conn: conn
  } do
    f = board_fixture()

    ids =
      for index <- 1..11 do
        id = create_ticket(f)
        assert {:ok, _} = save(f.requester, id, Map.put(values(), "summary", "Proposta #{index}"))
        id
      end

    {:ok, _} = WorkflowCatalog.publish(f.admin, f.definition, f.bindings, 2)
    conn = login(conn, f.requester)
    {:ok, board, _} = live(conn, ~p"/o/horizonte/processos/#{f.version.workflow_id}")

    board
    |> form("#process-record-filters",
      record_filter: %{version_id: to_string(f.version.id), query: "Aprovação"}
    )
    |> render_submit()

    board |> element("#board-next-draft") |> render_click()
    assert has_element?(board, "#board-count-draft", "1 exibidos de 11")

    {:ok, stage_flow, _} =
      board |> element("#board-flow-review") |> render_click() |> follow_redirect(conn)

    assert has_element?(stage_flow, "#flow-version[data-version-id='#{f.version.id}']")
    assert has_element?(stage_flow, "#flow-board-context")
    assert has_element?(stage_flow, "#graph-nodes [data-stage='review'].focused")
    assert has_element?(stage_flow, "#graph-inspection-connections", "Solicitar correção")
    refute has_element?(stage_flow, "#graph-current-status")

    {:ok, board, _} =
      stage_flow |> element("#flow-back-process") |> render_click() |> follow_redirect(conn)

    assert has_element?(board, "#board-version[data-version-id='#{f.version.id}']")
    assert has_element?(board, "#record_filter_query[value='Aprovação']")
    assert has_element?(board, "#board-count-draft", "1 exibidos de 11")

    {:ok, record, _} =
      board
      |> element("#open-process-record-#{hd(ids)}")
      |> render_click()
      |> follow_redirect(conn)

    {:ok, flow, _} =
      record |> element("#record-flow-link") |> render_click() |> follow_redirect(conn)

    assert has_element?(flow, "#flow-version[data-version-id='#{f.version.id}']")

    {:ok, restored, _} =
      flow |> element("#flow-back-process") |> render_click() |> follow_redirect(conn)

    assert has_element?(restored, "#record_presentations-board[aria-pressed='true']")
    assert has_element?(restored, "#board-version[data-version-id='#{f.version.id}']")
    assert has_element?(restored, "#record_filter_query[value='Aprovação']")
    assert has_element?(restored, "#board-count-draft", "1 exibidos de 11")
    assert has_element?(restored, "#open-process-record-#{hd(ids)}")
    refute has_element?(restored, "#open-process-record-#{List.last(ids)}")
  end

  test "historical boards beyond the discovery page remain distinct and reachable", %{conn: conn} do
    f = workflow_fixture()

    views =
      for index <- 1..20 do
        %{
          "key" => "old_#{index}",
          "label" => "Visão anterior #{index}",
          "type" => if(index >= 19, do: "board", else: "table"),
          "columns" => ["stage"],
          "filters" => []
        }
      end

    definition = Map.put(f.definition, "views", views)
    {:ok, old} = WorkflowCatalog.publish(f.admin, definition, f.bindings, 1)
    old_id = create_ticket(%{f | version: old})

    current_definition =
      Map.put(
        f.definition,
        "views",
        Enum.map(views, fn view ->
          %{view | "key" => "new_" <> view["key"], "type" => "table"}
        end)
      )

    {:ok, current} = WorkflowCatalog.publish(f.admin, current_definition, f.bindings, 2)
    create_ticket(%{f | version: current})
    conn = login(conn, f.requester)
    {:ok, process, _} = live(conn, ~p"/o/horizonte/processos/#{old.workflow_id}")
    refute has_element?(process, "#record_presentations-old_19")
    process |> element("#record-view-browser-next") |> render_click()
    assert has_element?(process, "#record_presentations-old_19", "Visão anterior 19")
    assert has_element?(process, "#record_presentations-old_20", "Visão anterior 20")
    process |> element("#record_presentations-old_20") |> render_click()
    assert has_element?(process, "#board-version[data-version-id='#{old.id}']")

    {:ok, record, _} =
      process
      |> element("#open-process-record-#{old_id}")
      |> render_click()
      |> follow_redirect(conn)

    {:ok, restored, _} =
      record |> element("#record-back-process") |> render_click() |> follow_redirect(conn)

    assert has_element?(restored, "#record_presentations-old_20[aria-pressed='true']")

    assert has_element?(
             restored,
             "#record-view-browser-pagination #record-view-browser-page",
             "Página 2 de 2"
           )
  end

  test "a configured list supplies the default board and retains its original bookmark", %{
    conn: conn
  } do
    f = workflow_fixture()
    id = create_ticket(f)
    key = hd(f.definition["views"])["key"]
    conn = login(conn, f.requester)
    path = ~p"/o/horizonte/processos/#{f.version.workflow_id}"
    {:ok, board, _} = live(conn, path)
    assert has_element?(board, "#record_presentations-process-board[aria-pressed=true]")
    assert has_element?(board, "#board-column-draft #open-process-record-#{id}")
    board |> element("#record_presentations-#{key}") |> render_click()
    assert has_element?(board, "#process-records #open-process-record-#{id}")
    {:ok, bookmarked, _} = live(conn, path <> "?view=" <> key)
    assert has_element?(bookmarked, "#record_presentations-#{key}[aria-pressed=true]")
    assert has_element?(bookmarked, "#process-records #open-process-record-#{id}")
  end

  test "a board-only publication offers a one-step list of its authorized cases", %{conn: conn} do
    f = board_fixture()
    id = create_ticket(f)

    {:ok, board, _} =
      live(login(conn, f.requester), ~p"/o/horizonte/processos/#{f.version.workflow_id}")

    board |> element("#record_presentations-list-board") |> render_click()
    assert has_element?(board, "#record_presentations-list-board[aria-pressed=true]")
    assert has_element?(board, "#process-records #open-process-record-#{id}")
    board |> element("#record_presentations-board") |> render_click()
    assert has_element?(board, "#board-column-draft #open-process-record-#{id}")
    assert has_element?(board, "#record_presentations-list-board[aria-pressed=false]")
  end

  test "the publication chooser opens a renamed historical table and its pinned flow", %{
    conn: conn
  } do
    f = workflow_fixture()
    id = create_ticket(f)
    [table] = f.definition["views"]

    definition =
      Map.put(f.definition, "views", [
        Map.merge(table, %{"type" => "board", "key" => "novo_quadro"})
      ])

    {:ok, latest} = WorkflowCatalog.publish(f.admin, definition, f.bindings, 1)
    conn = login(conn, f.requester)
    {:ok, board, _} = live(conn, ~p"/o/horizonte/processos/#{f.version.workflow_id}")
    assert has_element?(board, "#board-version[data-version-id='#{latest.id}']")

    board
    |> form("#process-record-filters", record_filter: %{version_id: to_string(f.version.id)})
    |> render_submit()

    assert has_element?(board, "#board-column-draft #open-process-record-#{id}")

    {:ok, flow, _} =
      board |> element("#board-flow-draft") |> render_click() |> follow_redirect(conn)

    assert has_element?(flow, "#flow-version[data-version-id='#{f.version.id}']")

    {:ok, restored, _} =
      flow |> element("#flow-back-process") |> render_click() |> follow_redirect(conn)

    assert has_element?(restored, "#board-column-draft #open-process-record-#{id}")
  end

  defp board_fixture do
    f = workflow_fixture()

    definition =
      Map.put(f.definition, "views", [
        %{
          "key" => "board",
          "label" => "Quadro de casos",
          "type" => "board",
          "columns" => ["stage", "request.summary"],
          "filters" => ["request.summary"]
        }
      ])

    {:ok, version} = WorkflowCatalog.publish(f.admin, definition, f.bindings, 1)
    %{f | definition: definition, version: version}
  end
end
