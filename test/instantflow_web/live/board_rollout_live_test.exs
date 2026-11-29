defmodule InstantflowWeb.BoardRolloutLiveTest do
  use InstantflowWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import Instantflow.WorkflowFixtures
  import Instantflow.IdentityFixtures, only: [login: 2]
  alias Instantflow.{Repo, WorkflowRuntime}
  alias Instantflow.WorkflowRuntime.Receipt

  setup do
    previous =
      for key <- [:process_boards, :board_actions, :board_drag],
          do: {key, Application.fetch_env(:instantflow, key)}

    on_exit(fn ->
      for {key, value} <- previous do
        case value do
          {:ok, v} -> Application.put_env(:instantflow, key, v)
          :error -> Application.delete_env(:instantflow, key)
        end
      end
    end)
  end

  test "drag, card decisions and both boards can be withdrawn after a confirmed decision" do
    f = workflow_fixture()
    id = create_ticket(f)
    {:ok, _} = save(f.requester, id, values())
    version = f.version
    url = ~p"/o/horizonte/processos/#{version.workflow_id}"
    Application.put_env(:instantflow, :board_drag, false)
    {:ok, board, _} = live(login(build_conn(), f.requester), url)
    assert has_element?(board, "#board-action-#{id}")
    refute has_element?(board, "[data-board-ticket='#{id}'][draggable=true]")
    render_hook(board, "board-targets", %{id: id})
    assert_reply(board, %{destinations: []})
    render_hook(board, "board-review", %{id: id, destination: "review"})
    refute has_element?(board, "#board-review-panel")
    board |> element("#board-action-#{id}") |> render_click()
    board |> form("#board-review-form", board_review: %{edge: "submit"}) |> render_change()
    board |> form("#board-review-form") |> render_submit()
    assert has_element?(board, "#board-column-review #open-process-record-#{id}")
    receipts = Repo.aggregate(Receipt, :count)

    Application.put_env(:instantflow, :board_actions, false)
    {:ok, observer, _} = live(login(build_conn(), f.reviewer), url)
    assert has_element?(observer, "#board-column-review #open-process-record-#{id}")
    refute has_element?(observer, "#board-action-#{id}")
    render_hook(observer, "board-review", %{id: id})
    refute has_element?(observer, "#board-review-panel")
    Application.put_env(:instantflow, :process_boards, false)
    {:ok, list, _} = live(login(build_conn(), f.reviewer), url)
    refute has_element?(list, "#process-stage-board")
    assert has_element?(list, "a[href*='/registros/#{id}']")

    {:ok, ticket, _} =
      live(
        login(build_conn(), f.reviewer),
        ~p"/o/horizonte/processos/#{version.workflow_id}/registros/#{id}"
      )

    assert has_element?(ticket, "#history")

    assert {:ok, %{ticket: %{stage: "review", workflow_version_id: pin}}} =
             WorkflowRuntime.get(f.reviewer, id)

    assert pin == version.id
    assert Repo.aggregate(Receipt, :count) == receipts

    family = Instantflow.EnrollmentFixtures.enrollment_fixture()

    {:ok, portal, _} =
      live(
        login(build_conn(), family.parent),
        ~p"/o/horizonte/processos/#{family.version.workflow_id}/participacao/family_portal"
      )

    refute has_element?(portal, "#participant-board")
    assert has_element?(portal, "a[href*='/registros/#{family.enrollment.id}']")
  end
end
