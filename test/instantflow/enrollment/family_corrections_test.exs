defmodule Instantflow.Enrollment.FamilyCorrectionsTest do
  use Instantflow.DataCase, async: true
  import Instantflow.EnrollmentFixtures
  alias Instantflow.{BuilderFixtures, Repo, Tenant, WorkflowRuntime}
  alias Instantflow.WorkflowFixtures
  alias Instantflow.WorkflowRuntime.{Event, FamilyCorrections, ParticipantPages, Ticket}

  setup do
    f = enrollment_fixture()
    {:ok, doc} = upload(f.parent, f.enrollment.id, "declaracao.pdf", pdf())
    {:ok, _} = parent_save(f, parent_values(doc.object_key))
    {:ok, _} = parent_submit(f)
    {:ok, f: f}
  end

  test "the coordinator validates a separate public instruction and keeps the two values apart on retries",
       %{f: f} do
    cmd =
      WorkflowFixtures.transition_command(
        f.admin,
        f.enrollment.id,
        "correct",
        "Internal review note"
      )

    assert {:error, :family_instruction_required} = WorkflowRuntime.command(f.admin, cmd)

    assert {:error, :family_instruction_required} =
             WorkflowRuntime.command(f.admin, Map.put(cmd, "family_instruction", "  "))

    assert {:error, :invalid_family_instruction} =
             WorkflowRuntime.command(
               f.admin,
               Map.put(cmd, "family_instruction", String.duplicate("a", 2001))
             )

    assert {:error, :invalid_family_instruction} =
             WorkflowRuntime.command(f.admin, Map.put(cmd, "family_instruction", %{}))

    instruction = "Confira o ano escolar."
    command = Map.put(cmd, "family_instruction", "  " <> instruction <> "  ")
    assert {:ok, receipt} = WorkflowRuntime.command(f.admin, command)
    assert {:ok, ^receipt} = WorkflowRuntime.command(f.admin, command)

    assert {:error, :idempotency_mismatch} =
             WorkflowRuntime.command(f.admin, %{
               command
               | "family_instruction" => "Confira o nome."
             })

    assert {:ok,
            %{family_correction: %{instruction: ^instruction, resubmit: "resubmit"}, history: []} =
              family} = portal(f)

    refute inspect(family) =~ "Internal review note"

    assert {:ok, review} =
             ParticipantPages.review(
               f.parent,
               f.version.workflow_id,
               "family_portal",
               f.version.id,
               f.enrollment.id
             )

    assert review.family_correction == family.family_correction
    refute inspect(review) =~ "Internal review note"

    assert {:ok, staff} = WorkflowRuntime.get(f.admin, f.enrollment.id)
    assert Enum.find(staff.events, &(&1.operation == "correct")).reason == "Internal review note"
    assert {:ok, external} = WorkflowRuntime.get(f.parent, f.enrollment.id)
    refute inspect(external) =~ "Internal review note"
    refute inspect(external) =~ instruction

    stranger =
      BuilderFixtures.invite_external(f.admin, "other-#{Ecto.UUID.generate()}@example.test")

    assert {:error, :not_found} = portal(f, stranger)
    assert {:ok, _} = revoke(f)
    assert {:error, :not_found} = portal(f)
  end

  test "only the active correction is released after edits, resubmission and a subsequent correction",
       %{f: f} do
    correct = fn instruction ->
      cmd = WorkflowFixtures.transition_command(f.admin, f.enrollment.id, "correct", "Private")
      WorkflowRuntime.command(f.admin, Map.put(cmd, "family_instruction", instruction))
    end

    {:ok, _} = correct.("Confira o ano.")

    {:ok, _} =
      ParticipantPages.save(
        f.parent,
        f.version.workflow_id,
        "family_portal",
        f.enrollment.id,
        "application",
        %{"school_year" => "7º ano"},
        observed(f),
        Ecto.UUID.generate()
      )

    assert {:ok, %{family_correction: %{instruction: "Confira o ano."}}} = portal(f)

    injected = WorkflowFixtures.transition_command(f.parent, f.enrollment.id, "resubmit")

    assert {:error, :invalid_family_instruction} =
             WorkflowRuntime.command(
               f.parent,
               Map.put(injected, "family_instruction", "Unexpected")
             )

    {:ok, _} = parent_submit(f)
    assert {:ok, %{family_correction: nil} = submitted} = portal(f)
    refute inspect(submitted) =~ "Confira o ano."

    {:ok, _} = correct.("Confira o nome.")
    assert {:ok, %{family_correction: %{instruction: "Confira o nome."}} = next} = portal(f)
    refute inspect(next) =~ "Confira o ano."
  end

  test "a correction recorded before family instructions existed never reveals its reason", %{
    f: f
  } do
    # Reproduce the old persisted event and ticket shape, without converting an internal note.
    {:ok, _} =
      Tenant.transaction(f.admin, fn _ ->
        ticket = Repo.get!(Ticket, f.enrollment.id)

        attrs = [
          stage: "correction",
          return_stage: ticket.stage,
          revision: ticket.revision + 1,
          stage_revision: ticket.stage_revision + 1
        ]

        current = ticket |> Ecto.Changeset.change(attrs) |> Repo.update!()

        Repo.insert!(%Event{
          organization_id: current.organization_id,
          ticket_id: current.id,
          operation: "correct",
          actor_id: f.admin.user_id,
          revision: current.revision,
          from_stage: ticket.stage,
          to_stage: current.stage,
          reason: "Legacy private reason"
        })
      end)

    assert {:ok, %{family_correction: %{instruction: nil, resubmit: "resubmit"}} = legacy} =
             portal(f)

    refute inspect(legacy) =~ "Legacy private reason"
  end

  test "independently named workflows use their declared family audience and resubmission path",
       %{f: f} do
    definition = Map.put(f.version.definition, "template_key", "independent_application")
    version = %{f.version | definition: definition}
    edge = Enum.find(definition["transitions"], &(&1["kind"] == "correction"))
    assert FamilyCorrections.requested?(version, edge)

    without_release =
      update_in(definition["interface"]["pages"], fn pages ->
        Enum.map(pages, fn
          %{"participant" => spec} = page ->
            Map.put(page, "participant", %{spec | "actions" => []})

          page ->
            page
        end)
      end)

    refute FamilyCorrections.requested?(%{version | definition: without_release}, edge)
  end

  test "an explicitly addressed instruction follows its verified relationship, page and return edge",
       %{f: f} do
    definition =
      f.version.definition
      |> Jason.encode!()
      |> String.replace(~s("family"), ~s("responsavel"))
      |> Jason.decode!()
      |> put_in(["transitions", Access.filter(&(&1["key"] == "correct")), "handoff"], %{
        "relationship" => "responsavel",
        "page" => "family_portal",
        "resubmit" => "resubmit"
      })

    page = Instantflow.WorkflowCatalog.ParticipantPages.find(definition, "family_portal")

    definition =
      update_in(definition["interface"]["pages"], &(&1 ++ [%{page | "key" => "other"}]))

    assert {:ok, version} =
             Instantflow.WorkflowCatalog.publish(
               f.admin,
               definition,
               f.version.bindings,
               f.version.number
             )

    ticket = create_record(f.admin, version.workflow_id)
    f = %{f | version: version, enrollment: ticket}

    command = fn operation, revision ->
      relationship_command(ticket.id, f.parent.id, operation, revision)
      |> Map.put("relationship", "responsavel")
    end

    assert {:ok, pending} = Instantflow.Participants.command(f.admin, command.("create", 0))
    assert {:error, :not_found} = portal(f)

    assert {:ok, _} =
             Instantflow.Participants.command(f.admin, command.("verify", pending["revision"]))

    assert {:ok, doc} = upload(f.parent, ticket.id, "documento.pdf", pdf())
    assert {:ok, _} = parent_save(f, parent_values(doc.object_key))
    assert {:ok, _} = parent_submit(f)

    cmd = WorkflowFixtures.transition_command(f.admin, ticket.id, "correct", "Private staff note")
    assert {:error, :family_instruction_required} = WorkflowRuntime.command(f.admin, cmd)

    assert {:ok, _} =
             WorkflowRuntime.command(f.admin, Map.put(cmd, "family_instruction", "Revise o ano."))

    assert {:ok,
            %{family_correction: %{instruction: "Revise o ano.", review_label: label}} = family} =
             portal(f)

    assert label == Enum.find(definition["stages"], &(&1["key"] == "documents"))["label"]
    refute inspect(family) =~ "Private staff note"

    assert {:ok, %{family_correction: nil} = other} =
             ParticipantPages.get(f.parent, version.workflow_id, "other", ticket.id)

    refute inspect(other) =~ "Revise o ano."
    assert {:ok, _} = parent_submit(f)
    assert {:ok, %{family_correction: nil}} = portal(f)
  end

  defp observed(f) do
    {:ok, p} = portal(f)
    field = Enum.find(p.fields, &(&1.ref == "application.school_year"))
    %{stage_revision: p.stage_revision, section_revision: field.revision}
  end
end
