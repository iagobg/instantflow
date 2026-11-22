defmodule InstantflowWeb.ParticipantBoardLiveTest do
  use InstantflowWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Instantflow.EnrollmentFixtures
  import Instantflow.IdentityFixtures, only: [login: 2]
  alias Instantflow.{Repo, WorkflowCatalog}
  alias Instantflow.WorkflowRuntime.{ParticipantBoards, ParticipantPages}

  test "a family finds a ticket on its second card page, retains its context, and cannot find a different family's ticket" do
    f = enrollment_fixture()

    read_cost = fn ->
      Instantflow.QuerySourceProbe.capture(
        ~w(ticket_participants section_assignments ticket_sections transition_events),
        fn ->
          ParticipantBoards.read(f.parent, f.version.workflow_id, "family_portal", %{})
        end
      )
    end

    {single_board, single_cost} = read_cost.()
    assert map_size(single_board.actions) == 1

    for _ <- 1..10 do
      row = create_record(f.admin, f.version.workflow_id)
      link(f.admin, f.parent, row.id)
    end

    {dense_board, dense_cost} = read_cost.()
    assert map_size(dense_board.actions) == 10
    assert dense_cost == single_cost
    assert dense_cost["ticket_participants"] == 1
    assert dense_cost["ticket_sections"] == 0
    assert dense_cost["transition_events"] == 0
    other = create_record(f.admin, f.version.workflow_id)

    other_family =
      Instantflow.BuilderFixtures.invite_external(
        f.admin,
        "other-#{Ecto.UUID.generate()}@example.test"
      )

    link(f.admin, other_family, other.id)
    {:ok, board, _} = live(login(build_conn(), f.parent), portal_path(f))
    assert has_element?(board, "#participant-count", "11")
    assert has_element?(board, "#stage-board-columns > section")

    assert board
           |> element("#stage-board-columns")
           |> render()
           |> LazyHTML.from_fragment()
           |> LazyHTML.query("article")
           |> Enum.count() == 10

    refute has_element?(board, "#participant-open-#{f.enrollment.id}")
    find(board, other.id)
    assert has_element?(board, "#participant-search-results", "Nenhum registro")
    refute has_element?(board, "#participant-match-#{other.id}")

    find(board, "##{f.enrollment.id}")
    board |> element("#participant-match-#{f.enrollment.id}") |> render_click()
    assert_patch(board)
    assert has_element?(board, "#participant-open-#{f.enrollment.id}")
    assert has_element?(board, "#participant-count", "11")

    detail_path = href(board, "#participant-open-#{f.enrollment.id}")
    {:ok, detail, _} = live(login(build_conn(), f.parent), detail_path)
    return_path = href(detail, "#participant-return")
    {:ok, restored, _} = live(login(build_conn(), f.parent), return_path)
    assert has_element?(restored, "#participant-open-#{f.enrollment.id}")
    assert has_element?(restored, "#participant-match-#{f.enrollment.id}")
    restored |> element("#participant-list-tab") |> render_click()
    assert_patch(restored)
    assert has_element?(restored, "#participant-records #participant-open-#{f.enrollment.id}")
    refute has_element?(restored, "#participant-open-#{other.id}")

    {:ok, _} = revoke(f)
    send(board.pid, :permissions_changed)
    refute has_element?(board, "#participant-match-#{f.enrollment.id}")
    refute has_element?(board, "#participant-open-#{f.enrollment.id}")
    assert has_element?(board, "#participant-count", "10")
  end

  test "the chooser exposes an old renamed page without mixing its released status with the newer hidden one" do
    f = enrollment_fixture()
    key = "family_portal"
    original = Enum.find(f.version.definition["interface"]["pages"], &(&1["key"] == key))

    pages =
      Enum.map(f.version.definition["interface"]["pages"], fn
        ^original ->
          original
          |> Map.put("key", "new_family")
          |> Map.put("label", "Acompanhamento privado")
          |> put_in(["participant", "status"], false)

        page ->
          page
      end)

    latest = publish(f, put_in(f.version.definition, ["interface", "pages"], pages))
    row = create_record(f.admin, latest.workflow_id)
    link(f.admin, f.parent, row.id)

    {:ok, board, _} = live(login(build_conn(), f.parent), portal_path(f, "new_family"))
    assert has_element?(board, "#participant-column-heading-records", "Meus registros")
    refute has_element?(board, "#stage-board-columns [data-stage-tone]")
    refute has_element?(board, "#participant-stage-picker")
    refute has_element?(board, "#participant-board", hd(latest.definition["stages"])["label"])
    assert has_element?(board, "#participant-publication-#{f.version.id}-family_portal")

    find(board, row.id)
    assert has_element?(board, "#participant-match-#{row.id}")

    refute has_element?(
             board,
             "#participant-search-results",
             hd(latest.definition["stages"])["label"]
           )

    board |> element("#participant-publication-#{f.version.id}-family_portal") |> render_click()
    assert_patch(board)
    assert has_element?(board, "#participant-open-#{f.enrollment.id}")
    refute has_element?(board, "#participant-open-#{row.id}")
    assert has_element?(board, "#participant-stage-picker")

    find(board, row.id)
    board |> element("#participant-match-#{row.id}") |> render_click()
    assert_patch(board)
    assert has_element?(board, "#participant-column-heading-records")
    assert has_element?(board, "#participant-open-#{row.id}")
    refute has_element?(board, "#participant-stage-picker")

    assert [%{id: "records"}] =
             ParticipantBoards.read(f.parent, latest.workflow_id, "new_family", %{
               "stage" => "forged"
             }).columns
  end

  test "publication navigation pages only admitted pins and opens the first pin of the next window" do
    f = enrollment_fixture()

    [latest | _] =
      Enum.reduce(1..26, [f.version], fn n, [previous | _] = versions ->
        {:ok, next} =
          WorkflowCatalog.publish(
            f.admin,
            f.version.definition,
            f.version.bindings,
            previous.number
          )

        row = create_record(f.admin, next.workflow_id)
        if n != 13, do: link(f.admin, f.parent, row.id)
        [next | versions]
      end)

    board = ParticipantBoards.read(f.parent, latest.workflow_id, "family_portal", %{})
    assert board.version.id == latest.id
    assert length(board.versions) == 25
    assert board.version_pages == 2
    refute Enum.any?(board.versions, &(&1.number == f.version.number + 13))

    next =
      ParticipantBoards.read(f.parent, latest.workflow_id, "family_portal", %{
        "version_page" => "2"
      })

    assert [%{id: id}] = next.versions
    assert id == f.version.id
    assert next.version.id == id
    assert next.version_page == 2
    assert [%{ids: [old_id]}] = next.columns
    assert old_id == f.enrollment.id

    pinned =
      ParticipantBoards.read(f.parent, latest.workflow_id, "family_portal", %{
        "version_id" => to_string(id)
      })

    assert pinned.version_page == 2
    assert pinned.version.id == f.version.id
  end

  test "an archived pin remains readable without offering participant mutations" do
    f = enrollment_fixture()

    Repo.insert_all("retired_workflow_versions", [
      %{
        version_id: f.version.id,
        organization_id: f.admin.organization_id,
        reason: "Participant board archive fixture",
        inserted_at: DateTime.utc_now(:second)
      }
    ])

    {:ok, board, _} = live(login(build_conn(), f.parent), portal_path(f))
    assert has_element?(board, "#participant-board", "somente leitura")

    {:ok, detail, _} =
      live(login(build_conn(), f.parent), href(board, "#participant-open-#{f.enrollment.id}"))

    assert has_element?(detail, "#participant-archived")
    refute has_element?(detail, "#participant-action-submit")
    refute has_element?(detail, "#participant-upload")
    refute has_element?(detail, "[id='participant-input-application.student_name']")

    assert {:error, :retired_version} =
             ParticipantPages.save(
               f.parent,
               f.version.workflow_id,
               "family_portal",
               f.enrollment.id,
               "application",
               %{"student_name" => "Tentativa"},
               %{stage_revision: 1, section_revision: 1},
               Ecto.UUID.generate()
             )
  end

  defp find(view, id) do
    view |> form("#participant-ticket-search", find: %{query: to_string(id)}) |> render_submit()
    assert_patch(view)
  end

  defp href(view, selector) do
    view
    |> element(selector)
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("a")
    |> LazyHTML.attribute("href")
    |> hd()
  end

  defp portal_path(f, key \\ "family_portal"),
    do:
      ~p"/o/#{f.parent.organization.slug}/processos/#{f.version.workflow_id}/participacao/#{key}"

  defp publish(f, definition) do
    {:ok, latest} =
      WorkflowCatalog.publish(f.admin, definition, f.version.bindings, f.version.number)

    latest
  end
end
