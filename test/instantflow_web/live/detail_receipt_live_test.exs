defmodule InstantflowWeb.DetailReceiptLiveTest do
  use InstantflowWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Instantflow.IdentityFixtures, only: [login: 2]
  alias Instantflow.{EnrollmentFixtures, WorkflowFixtures}

  test "staff recovery confirms only this record's original command and keeps an untouched form clean" do
    f = WorkflowFixtures.workflow_fixture()
    id = WorkflowFixtures.create_ticket(f)
    path = ~p"/o/horizonte/solicitacoes/#{id}"
    {:ok, view, _} = live(login(build_conn(), f.requester), path)
    section = "#section-form-request"
    saved = hidden(view, section, "detail_receipt")

    render_hook(view, "detail-receipts", %{tokens: [saved]})
    assert_reply(view, %{confirmed: []})

    saved = hidden(view, section, "detail_receipt")

    before = %{
      "section" => %{"summary" => "", "justification" => ""},
      "key" => "request",
      "observed" => %{
        "key" => hidden(view, section, "observed[key]"),
        "revision" => hidden(view, section, "observed[revision]"),
        "stage_revision" => hidden(view, section, "observed[stage_revision]")
      },
      "pending" => "false",
      "baseline" => hidden(view, section, "baseline")
    }

    view |> form(section, section: WorkflowFixtures.values()) |> render_submit()
    assert_push_event(view, "detail-command-settled", %{token: ^saved})
    {:ok, remounted, _} = live(login(build_conn(), f.requester), path)
    render_change(remounted, "recover_draft", before)
    refute has_element?(remounted, "#conflict-request")
    render_hook(remounted, "detail-receipts", %{tokens: [saved, saved <> "changed"]})
    assert_reply(remounted, %{confirmed: [^saved]})
    refute has_element?(remounted, "#review-submit[disabled]")
    remounted |> element("#review-submit") |> render_click()
    advanced = hidden(remounted, "#transition-form", "detail_receipt")

    remounted
    |> form("#transition-form", action: %{reason: ""})
    |> render_submit(%{"transition" => "submit"})

    render_hook(remounted, "detail-receipts", %{tokens: [saved, advanced]})
    assert_reply(remounted, %{confirmed: [^saved, ^advanced]})
    other_id = WorkflowFixtures.create_ticket(f)
    assert [] == InstantflowWeb.DetailReceipt.confirmed(f.requester, other_id, :staff, [saved])
    {:ok, reviewer, _} = live(login(build_conn(), f.reviewer), path)
    render_hook(reviewer, "detail-receipts", %{tokens: [saved, advanced]})
    assert_reply(reviewer, %{confirmed: []})
  end

  test "family proof refers to its released field and submitting page, and expires with relationship authority" do
    f = EnrollmentFixtures.enrollment_fixture()
    id = f.enrollment.id

    path =
      ~p"/o/horizonte/processos/#{f.version.workflow_id}/participacao/family_portal/registros/#{id}"

    {:ok, page, _} = live(login(build_conn(), f.parent), path)
    section = "[id='participant-field-application.student_name']"
    saved = hidden(page, section, "detail_receipt")
    page |> form(section, field: %{value: "Família"}) |> render_submit()
    {:ok, remounted, _} = live(login(build_conn(), f.parent), path)
    render_hook(remounted, "detail-receipts", %{tokens: [saved]})
    assert_reply(remounted, %{confirmed: [^saved]})

    assert has_element?(
             remounted,
             "[id='participant-input-application.student_name'][value='Família']"
           )

    surface = {:participant, f.version.workflow_id, "family_portal"}
    assert [] == InstantflowWeb.DetailReceipt.confirmed(f.parent, id, :staff, [saved])
    {:ok, _} = EnrollmentFixtures.revoke(f)
    assert [] == InstantflowWeb.DetailReceipt.confirmed(f.parent, id, surface, [saved])
  end

  defp hidden(view, selector, name) do
    view
    |> element(selector <> " input[name='" <> name <> "']")
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("input")
    |> LazyHTML.attribute("value")
    |> hd()
  end
end
