defmodule Instantflow.Demo.SchoolTest do
  use Instantflow.DataCase, async: true
  alias Instantflow.Demo.School
  alias Instantflow.{Identity, WorkflowRuntime}
  alias Instantflow.Identity.{Organization, User}
  alias Instantflow.WorkflowCatalog.Version
  alias Instantflow.WorkflowRuntime.{Event, Ticket}
  import Instantflow.WorkflowFixtures, only: [transition: 3]

  @password "fictional-demo-password-123"

  test "populates authorized cases, valid financial history and a correction path; repeat preserves work" do
    report = School.install!(@password, Repo)

    assert %{total: 8, stages: stages} =
             Enum.find(report.versions, &(&1.workflow == "requisition"))

    assert stages == %{
             "draft" => 2,
             "academic" => 1,
             "finance" => 1,
             "purchase" => 1,
             "receiving" => 1,
             "complete" => 1,
             "cancelled" => 1
           }

    org = Repo.get_by!(Organization, slug: "horizonte")
    presenter = scope("admin", org.id)
    staff = scope("docente", org.id)
    assert WorkflowRuntime.search(presenter).total == 26
    assert WorkflowRuntime.search(staff).total == 1
    workflow_id = Repo.get!(Version, hd(report.versions).version_id).workflow_id
    board = Instantflow.WorkflowCatalog.Views.search(presenter, workflow_id, "board")
    assert length(board.rows) == 8

    assert Enum.all?(board.rows, fn row ->
             Enum.any?(
               row.cells,
               &(&1.key == "request.summary" and is_binary(&1.value) and &1.value != "")
             )
           end)

    assert length(Instantflow.WorkflowCatalog.Views.search(staff, workflow_id, "board").rows) == 1
    own = hd(WorkflowRuntime.search(staff).tickets)

    other =
      Repo.one!(from t in Ticket, where: t.workflow_id == ^workflow_id and t.stage == "finance")

    assert {:error, :not_found} = WorkflowRuntime.get(staff, other.id)
    assert {:ok, _} = transition(staff, own.id, "submit")
    assert {:error, :forbidden} = transition(staff, own.id, "academic_approve")
    assert {:ok, _} = transition(presenter, own.id, "academic_approve")
    assert {:ok, _} = transition(presenter, own.id, "reserve")

    corrected =
      Repo.one!(from t in Ticket, where: t.workflow_id == ^workflow_id and t.stage == "draft")

    {:ok, data} = WorkflowRuntime.get(presenter, corrected.id)
    assert "request" in data.editable

    assert Enum.any?(
             data.events,
             &(&1.operation == "revise_academic" and &1.from_stage == "academic")
           )

    assert Enum.any?(
             data.sections,
             &(&1.key == "request" and String.length(&1.values["summary"]) > 10)
           )

    before = snapshot()
    School.install!("different-demo-password-456", Repo)
    assert snapshot() == before
    assert {:ok, _} = Identity.authenticate("admin@escola.example", @password)

    assert {:error, :invalid_credentials} =
             Identity.authenticate("admin@escola.example", "different-demo-password-456")

    refute Enum.any?(presenter.grants, &(&1.role in ["dean", "counselor", "finance_reverser"]))
  end

  test "retired pins remain intact while a new supported publication becomes primary" do
    report = School.install!(@password, Repo)
    old = hd(report.versions)
    version = Repo.get!(Version, old.version_id)

    old_tickets =
      Repo.all(from t in Ticket, where: t.workflow_version_id == ^version.id, order_by: t.id)

    Repo.insert_all("retired_workflow_versions", [
      %{
        version_id: version.id,
        organization_id: version.organization_id,
        reason: "Synthetic retirement acceptance",
        inserted_at: DateTime.utc_now(:second)
      }
    ])

    report = School.install!(@password, Repo)

    assert [%{primary: false, total: 8}, %{primary: true, total: 8}] =
             Enum.filter(report.versions, &(&1.workflow == "requisition"))

    assert Repo.all(from t in Ticket, where: t.workflow_version_id == ^version.id, order_by: t.id) ==
             old_tickets

    before = snapshot()
    School.install!(@password, Repo)
    assert snapshot() == before
  end

  test "expanded school has valid documents, simulated retries and private incident assignments" do
    report = School.install!(@password, Repo)

    assert Map.new(report.versions, &{&1.workflow, &1.total}) ==
             %{"requisition" => 8, "enrollment" => 12, "field_trip" => 6, "incident" => 3}

    assert length(report.roles) == 13
    assert length(Enum.uniq_by(report.roles, & &1.email)) == 13
    org = Repo.get_by!(Organization, slug: "horizonte")
    presenter = scope("admin", org.id)
    staff = scope("docente", org.id)
    family = scope("familia.alves", org.id)
    dean = scope("direcao", org.id)
    counselor = scope("orientacao", org.id)
    author = scope("compras", org.id)
    enrollment = Enum.find(report.versions, &(&1.workflow == "enrollment"))

    enrollment_version = Repo.get!(Version, enrollment.version_id)

    enrollment_board =
      Instantflow.WorkflowRuntime.StageBoards.read(
        presenter,
        enrollment_version.workflow_id,
        "board",
        %{}
      )

    assert enrollment_board.total == 12

    assert Enum.all?(enrollment_board.rows, fn row ->
             Enum.any?(row.cells, &(&1.key == "application.student_name" and is_binary(&1.value)))
           end)

    assert enrollment.stages == %{
             "draft" => 2,
             "documents" => 2,
             "correction" => 1,
             "academic" => 2,
             "payment" => 2,
             "provisioning" => 2,
             "complete" => 1
           }

    assert Repo.aggregate(Instantflow.Enrollment.Document, :count) == 12

    assert Repo.aggregate(
             from(d in Instantflow.Enrollment.Document, where: d.status == "ready"),
             :count
           ) == 7

    completed =
      Repo.one!(
        from t in Ticket,
          where: t.workflow_version_id == ^enrollment.version_id and t.stage == "complete"
      )

    {:ok, portal} =
      WorkflowRuntime.ParticipantPages.get(
        family,
        completed.workflow_id,
        "family_portal",
        completed.id
      )

    correction = Enum.find(enrollment_board.rows, &(&1.stage == "correction"))

    assert {:ok, %{family_correction: %{instruction: instruction}}} =
             WorkflowRuntime.ParticipantPages.get(
               scope("familia", org.id),
               completed.workflow_id,
               "family_portal",
               correction.id
             )

    assert instruction =~ "Altere o campo Ano/série"
    refute inspect(portal) =~ "Avaliação interna fictícia"
    {:ok, family_data} = WorkflowRuntime.get(family, completed.id)
    assert Enum.map(family_data.sections, & &1.key) == ["application"]
    assert {:error, :not_found} = WorkflowRuntime.get(staff, completed.id)

    provisioning =
      Repo.all(
        from m in Instantflow.Delivery.Message,
          where: m.kind == "simulate_provisioning",
          order_by: m.id
      )

    assert Enum.frequencies_by(provisioning, & &1.status) == %{"failed" => 2, "succeeded" => 1}
    assert Enum.find(provisioning, &(&1.status == "succeeded")).attempts == 2

    incident = Enum.find(report.versions, &(&1.workflow == "incident"))
    tickets = Repo.all(from t in Ticket, where: t.workflow_version_id == ^incident.version_id)

    for ticket <- tickets do
      assert {:error, :not_found} = WorkflowRuntime.get(presenter, ticket.id)
      assert {:error, :not_found} = WorkflowRuntime.get(staff, ticket.id)
      assert {:error, :not_found} = WorkflowRuntime.get(family, ticket.id)
      {:ok, data} = WorkflowRuntime.get(dean, ticket.id)
      refute Enum.any?(data.sections, &(&1.key == "support"))
      {:ok, reporter_data} = WorkflowRuntime.get(author, ticket.id)
      assert Enum.map(reporter_data.sections, & &1.key) == ["report"]

      if ticket.stage == "triage" do
        assert {:error, :not_found} = WorkflowRuntime.get(counselor, ticket.id)
      else
        {:ok, assigned_data} = WorkflowRuntime.get(counselor, ticket.id)
        notes = Enum.find(assigned_data.sections, &(&1.key == "support"))
        assert notes.values["notes"] =~ "Nota privada fictícia"
        refute Enum.any?(assigned_data.sections, &(&1.key in ["discipline", "communication"]))
      end
    end

    # An edited new scenario stays edited, with no duplicate documents or attempts.
    trip = Enum.find(report.versions, &(&1.workflow == "field_trip"))

    draft =
      Repo.one!(
        from t in Ticket, where: t.workflow_version_id == ^trip.version_id and t.stage == "draft"
      )

    assert {:ok, _} = transition(author, draft.id, "submit")
    before = snapshot()
    School.install!(@password, Repo)
    assert snapshot() == before
  end

  test "known enrollment board upgrade publishes without rewriting previous pins" do
    report = School.install!(@password, Repo)
    org = Repo.get_by!(Organization, slug: "horizonte")
    presenter = scope("admin", org.id)
    current = Enum.find(report.versions, &(&1.workflow == "enrollment"))
    current_version = Repo.get!(Version, current.version_id)

    previous_tickets =
      Repo.all(
        from t in Ticket, where: t.workflow_version_id == ^current.version_id, order_by: t.id
      )

    {:ok, old_style} =
      Instantflow.WorkflowCatalog.publish(
        presenter,
        Instantflow.Examples.definition("enrollment"),
        current_version.bindings,
        current_version.number
      )

    report = School.install!(@password, Repo)
    enrollments = Enum.filter(report.versions, &(&1.workflow == "enrollment"))

    assert [
             %{primary: false, total: 12},
             %{primary: false, total: 0},
             %{primary: true, total: 12}
           ] = enrollments

    assert Repo.get!(Version, old_style.id).definition ==
             Instantflow.Examples.definition("enrollment")

    assert Repo.all(
             from t in Ticket, where: t.workflow_version_id == ^current.version_id, order_by: t.id
           ) == previous_tickets

    before = snapshot()
    School.install!(@password, Repo)
    assert snapshot() == before
  end

  test "school setup upgrades the stock incident and preserves historical cases and their privacy" do
    report = School.install!(@password, Repo)

    current =
      Repo.get!(Version, Enum.find(report.versions, &(&1.workflow == "incident")).version_id)

    presenter = scope("admin", current.organization_id)
    teacher = scope("compras", current.organization_id)

    original =
      Application.app_dir(:instantflow, "priv/workflow_upgrades/incident_v1.json")
      |> File.read!()
      |> Jason.decode!()

    bindings = update_in(current.bindings, ["roles"], &Map.delete(&1, "recipient"))

    {:ok, old} =
      Instantflow.WorkflowCatalog.publish(presenter, original, bindings, current.number)

    refute Instantflow.Examples.upgradeable?(
             "incident",
             %{old | definition: Map.put(original, "name", "Customizado")},
             current.bindings
           )

    refute Instantflow.Examples.upgradeable?(
             "incident",
             %{old | bindings: put_in(bindings, ["roles", "dean"], ["admin"])},
             current.bindings
           )

    assert {:ok, %{"ticket_id" => id}} =
             WorkflowRuntime.command(teacher, %{
               "operation" => "create",
               "workflow_id" => old.workflow_id,
               "expected_version_id" => old.id,
               "key" => Ecto.UUID.generate()
             })

    assert {:ok, _} =
             Instantflow.FinanceFixtures.save(teacher, id, "report", %{
               "facts" => "Relato histórico"
             })

    {:ok, history} = WorkflowRuntime.get(teacher, id)
    assert history.ticket.workflow_version_id == old.id
    deliveries = from m in Instantflow.Delivery.Message, where: m.ticket_id == ^id, order_by: m.id
    original_deliveries = Repo.all(deliveries)
    assert Enum.all?(original_deliveries, &is_nil(&1.recipient_membership_id))

    updated = School.install!(@password, Repo)
    primary = Enum.find(updated.versions, &(&1.workflow == "incident" and &1.primary))
    assert primary.total == 3
    publication = Repo.get!(Version, primary.version_id)
    assert publication.number == old.number + 1
    assert publication.definition == Instantflow.Examples.definition("incident")
    assert publication.bindings == current.bindings
    assert Repo.get!(Version, old.id).definition == original
    assert {:ok, preserved} = WorkflowRuntime.get(teacher, id)
    assert preserved.ticket == history.ticket
    assert preserved.sections == history.sections
    assert preserved.events == history.events
    refute Repo.get_by(Instantflow.Participants.Relationship, ticket_id: id)
    assert Repo.all(deliveries) == original_deliveries

    before = snapshot()
    School.install!(@password, Repo)
    assert snapshot() == before
  end

  test "family accounts have disjoint sibling groups and cannot read or edit other enrollments" do
    report = School.install!(@password, Repo)
    org = Repo.get_by!(Organization, slug: "horizonte")

    version =
      Repo.get!(Version, Enum.find(report.versions, &(&1.workflow == "enrollment")).version_id)

    groups = [
      {"familia", [1, 5]},
      {"familia.santos", [2, 6]},
      {"familia.costa", [3, 7]},
      {"familia.lima", [4, 8]},
      {"familia.rocha", [9, 10]},
      {"familia.alves", [11, 12]}
    ]

    for {prefix, indices} <- groups do
      family = scope(prefix, org.id)

      own =
        Enum.map(indices, fn index ->
          Repo.get_by!(Instantflow.WorkflowRuntime.Receipt,
            operation: "create",
            key: "demo:d01:enrollment:1:v#{version.id}:case#{index}"
          ).ticket_id
        end)

      visible =
        WorkflowRuntime.Projections.participant_search(
          family,
          version.workflow_id,
          "family_portal"
        )

      assert visible.total == 2
      assert Enum.sort(Enum.map(visible.rows, & &1.id)) == Enum.sort(own)

      for ticket <- Repo.all(from t in Ticket, where: t.workflow_version_id == ^version.id) do
        result =
          WorkflowRuntime.ParticipantPages.get(
            family,
            version.workflow_id,
            "family_portal",
            ticket.id
          )

        if ticket.id in own do
          assert {:ok, _} = result
        else
          assert {:error, :not_found} = result
          assert {:error, :not_found} = WorkflowRuntime.get(family, ticket.id)

          assert {:error, _} =
                   WorkflowRuntime.ParticipantPages.save(
                     family,
                     version.workflow_id,
                     "family_portal",
                     ticket.id,
                     "application",
                     %{"student_name" => "Forbidden"},
                     %{stage_revision: 1, section_revision: 1},
                     "foreign-#{family.id}-#{ticket.id}"
                   )
        end
      end
    end

    before = snapshot()
    School.install!(@password, Repo)
    assert snapshot() == before
  end

  test "legacy shared-family enrollment fixtures are rejected without rewriting their access" do
    report = School.install!(@password, Repo)
    org = Repo.get_by!(Organization, slug: "horizonte")
    registrar = scope("secretaria", org.id)
    family = scope("familia", org.id)
    other_family = scope("familia.santos", org.id)
    version = Enum.find(report.versions, &(&1.workflow == "enrollment"))

    id =
      Repo.get_by!(Instantflow.WorkflowRuntime.Receipt,
        operation: "create",
        key: "demo:d01:enrollment:1:v#{version.version_id}:case2"
      ).ticket_id

    # Reconstruct the topology of the previous fixture revision in this sandbox.
    Repo.delete_all(
      from r in Instantflow.Participants.Relationship,
        where: r.ticket_id == ^id and r.membership_id == ^other_family.id
    )

    command = %{
      "operation" => "create",
      "ticket_id" => id,
      "membership_id" => family.id,
      "relationship" => "family",
      "expected_revision" => 0,
      "key" => "legacy-family-create"
    }

    assert {:ok, linked} = Instantflow.Participants.command(registrar, command)

    assert {:ok, _} =
             Instantflow.Participants.command(
               registrar,
               %{
                 command
                 | "operation" => "verify",
                   "expected_revision" => linked["revision"],
                   "key" => "legacy-family-verify"
               }
             )

    before = snapshot()

    assert_raise RuntimeError, ~r/different family distribution/, fn ->
      School.install!(@password, Repo)
    end

    assert snapshot() == before
  end

  test "fixture validation fails explicitly before creating data" do
    for password <- [nil, "short", String.duplicate("x", 129)] do
      assert_raise ArgumentError, fn -> School.install!(password, Repo) end
    end

    assert Repo.aggregate(Organization, :count) == 0
  end

  defp scope(prefix, org_id),
    do: Identity.scope(Repo.get_by!(User, email: prefix <> "@escola.example").id, org_id)

  defp snapshot do
    %{
      tickets: Repo.all(from t in Ticket, order_by: t.id),
      events: Repo.aggregate(Event, :count),
      receipts: Repo.aggregate(Instantflow.WorkflowRuntime.Receipt, :count),
      entries: Repo.all(from e in Instantflow.Finance.Entry, order_by: e.id),
      accounts: Repo.all(from a in Instantflow.Finance.Account, order_by: a.id),
      outbox: Repo.aggregate(Instantflow.Delivery.Message, :count),
      documents: Repo.all(from d in Instantflow.Enrollment.Document, order_by: d.id),
      attempts: Repo.all(from a in Instantflow.Delivery.Attempt, order_by: a.id),
      relationships: Repo.all(from r in Instantflow.Participants.Relationship, order_by: r.id),
      access_events: Repo.aggregate(Instantflow.Organizations.Event, :count)
    }
  end
end
