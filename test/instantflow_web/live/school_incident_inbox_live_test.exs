defmodule InstantflowWeb.SchoolIncidentInboxLiveTest do
  use InstantflowWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Instantflow.IdentityFixtures, only: [login: 2]
  alias Instantflow.{Delivery, Identity, Repo, WorkflowRuntime}
  alias Instantflow.WorkflowRuntime.Ticket

  test "the installed school releases only the dean's message to the verified family's inbox" do
    report = Instantflow.Demo.School.install!("fictional-password-123", Repo)
    incident = Enum.find(report.versions, &(&1.workflow == "incident"))
    ticket = Repo.get_by!(Ticket, workflow_version_id: incident.version_id, stage: "followup")
    org = ticket.organization_id
    dean = scope("direcao", org)
    family = scope("familia.santos", org)
    unrelated = scope("familia.alves", org)
    detail = ~p"/o/horizonte/processos/#{ticket.workflow_id}/registros/#{ticket.id}"
    inbox = ~p"/o/horizonte/processos/#{ticket.workflow_id}/comunicacoes"

    {:ok, staff, _} = live(login(build_conn(), dean), detail)
    refute has_element?(staff, "#section-heading-support")

    staff
    |> form("#section-form-discipline", section: %{resolution: "RESOLUÇÃO INTERNA"})
    |> render_submit()

    staff
    |> form("#section-form-communication",
      section: %{message: "Encontro confirmado com a família."}
    )
    |> render_submit()

    staff |> element("#review-communicate") |> render_click()
    staff |> form("#transition-form") |> render_submit(%{"transition" => "communicate"})
    assert Repo.get!(Ticket, ticket.id).stage == "communication"

    staff
    |> form("#release-resolution_notice", release: %{recipient: family.id})
    |> render_submit()

    [message] = Delivery.Curated.inbox(family, ticket.workflow_id).rows
    assert {:ok, %{status: "failed"}} = Delivery.process(org, message.id)
    {:ok, waiting, _} = live(login(build_conn(), family), inbox)
    assert has_element?(waiting, "#curated-inbox article")
    refute has_element?(waiting, "#curated-inbox dd")
    staff |> element("#refresh-request") |> render_click()
    staff |> element("#retry-curated-#{message.id}") |> render_click()
    assert {:ok, %{status: "succeeded", attempts: 2}} = Delivery.process(org, message.id)
    staff |> element("#refresh-request") |> render_click()

    if has_element?(staff, "#review-request"),
      do: staff |> element("#review-request") |> render_click()

    staff |> element("#review-close") |> render_click()
    staff |> form("#transition-form") |> render_submit(%{"transition" => "close"})
    assert Repo.get!(Ticket, ticket.id).stage == "closed"

    family_conn = login(build_conn(), family)
    {:ok, directory, _} = live(family_conn, ~p"/o/horizonte/processos")
    refute has_element?(directory, "#open-process-#{ticket.workflow_id}")

    {:ok, delivered, _} =
      directory
      |> element("#inbox-entry-#{ticket.workflow_id}")
      |> render_click()
      |> follow_redirect(family_conn, inbox)

    assert has_element?(
             delivered,
             "#curated-inbox dd:only-of-type",
             "Encontro confirmado com a família."
           )

    assert [%{content: [%{"value" => "Encontro confirmado com a família."}]}] =
             Delivery.Curated.inbox(family, ticket.workflow_id).rows

    refute has_element?(delivered, "#curated-inbox", "RESOLUÇÃO INTERNA")
    refute has_element?(delivered, "#curated-inbox", "Nota privada")
    unrelated_conn = login(build_conn(), unrelated)
    {:ok, other_directory, _} = live(unrelated_conn, ~p"/o/horizonte/processos")
    refute has_element?(other_directory, "#inbox-entry-#{ticket.workflow_id}")
    {:ok, empty, _} = live(unrelated_conn, inbox)
    assert has_element?(empty, "#messages-empty")

    for actor <- [family, unrelated] do
      assert {:error, :not_found} = WorkflowRuntime.get(actor, ticket.id)
      assert {:error, {:live_redirect, _}} = live(login(build_conn(), actor), detail)
    end
  end

  defp scope(prefix, org),
    do: Identity.scope(Repo.get_by!(Identity.User, email: prefix <> "@escola.example").id, org)
end
