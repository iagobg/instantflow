defmodule InstantflowWeb.EnrollmentStaffCorrectionLiveTest do
  use InstantflowWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Instantflow.EnrollmentFixtures
  import Instantflow.IdentityFixtures, only: [login: 2]
  alias Instantflow.WorkflowRuntime

  @internal "Nota interna da Secretaria"
  @instruction "Confira o ano escolar e reenvie a matrícula."

  setup do
    f = enrollment_fixture()
    {:ok, doc} = upload(f.parent, f.enrollment.id, "matricula.pdf", pdf())
    {:ok, _} = parent_save(f, parent_values(doc.object_key))
    {:ok, _} = parent_submit(f)
    %{f: f}
  end

  test "the staff board requests a separate family instruction only for the correction", %{
    conn: conn,
    f: f
  } do
    id = f.enrollment.id

    {:ok, board, _} =
      live(login(conn, f.admin), ~p"/o/horizonte/processos/#{f.version.workflow_id}")

    board |> element("#board-action-#{id}") |> render_click()
    board |> form("#board-review-form", board_review: %{edge: "verify"}) |> render_change()
    refute has_element?(board, "#board-review-family-instruction")
    board |> form("#board-review-form", board_review: %{edge: "correct"}) |> render_change()
    assert has_element?(board, "#board-review-family-instruction[required]")
    assert has_element?(board, "label[for=board-review-reason]", "interno")

    board
    |> form("#board-review-form", board_review: %{reason: @internal, family_instruction: ""})
    |> render_submit()

    assert has_element?(board, "#board-review-notice", "família")
    assert has_element?(board, "#board-review-reason", @internal)

    board
    |> form("#board-review-form",
      board_review: %{reason: @internal, family_instruction: @instruction}
    )
    |> render_submit()

    assert has_element?(board, "#board-column-correction #open-process-record-#{id}")
    assert_recorded(f)
  end

  test "the staff ticket submits distinct internal and family text", %{conn: conn, f: f} do
    {:ok, record, _} =
      live(login(conn, f.admin), ~p"/o/horizonte/solicitacoes/#{f.enrollment.id}")

    refute has_element?(record, "#transition-family-instruction")
    record |> element("#other-case-actions #review-correct") |> render_click()
    assert has_element?(record, "label[for=action_reason]", "interno")

    record
    |> form("#transition-form", action: %{reason: @internal, family_instruction: @instruction})
    |> render_submit(%{"transition" => "correct"})

    refute has_element?(record, "#transition-family-instruction")
    assert_recorded(f)
  end

  defp assert_recorded(f) do
    assert {:ok, %{ticket: %{stage: "correction"}, events: events}} =
             WorkflowRuntime.get(f.admin, f.enrollment.id)

    assert Enum.any?(events, &(&1.operation == "correct" && &1.reason == @internal))
    assert {:ok, family} = portal(f)
    assert family.family_correction.instruction == @instruction
  end
end
