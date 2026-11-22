defmodule InstantflowWeb.ParticipantPresenceLiveTest do
  use InstantflowWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Instantflow.IdentityFixtures, only: [login: 2]
  import Instantflow.EnrollmentFixtures
  alias Instantflow.{BuilderFixtures, Repo, WorkflowCatalog, WorkflowRuntime.ParticipantPages}
  alias Instantflow.Collaboration.Presence
  alias Instantflow.Diagnostics.QueryProbe

  @student "application.student_name"
  @guardian "application.guardian_name"

  test "only a changed released field gets an anonymous notice; moving fields, discarding and idle expiry update it" do
    f = enrollment_fixture()
    viewer = open(f, second_guardian(f))
    writer = open(f, f.parent)
    topic = Presence.participant_topic(f.parent.organization_id, f.enrollment.id, "family_portal")
    key = to_string(f.parent.id)

    change(writer, @student, "")
    assert Presence.get_by_key(topic, key) == []
    change(writer, @student, "Primeiro rascunho")
    [initial] = Presence.get_by_key(topic, key).metas
    old_timer = state(writer).activity_timer
    change(writer, @student, "Outro rascunho")
    assert [^initial] = Presence.get_by_key(topic, key).metas

    refresh(viewer)
    assert has_element?(viewer, cue(@student))
    refute has_element?(viewer, cue(@guardian))

    assert has_element?(
             viewer,
             "#participant-editing-summary a[href='#participant-input-application.student_name']"
           )

    refute has_element?(viewer, "#participant-editing-summary", f.parent.user.name)
    refute has_element?(viewer, "#participant-record", "Outro rascunho")
    refute has_element?(writer, cue(@student))

    change(writer, @guardian, "Segundo campo")
    refresh(viewer)
    refute has_element?(viewer, cue(@student))
    assert has_element?(viewer, cue(@guardian))
    send(writer.pid, {:timeout, old_timer, :participant_editing_idle})
    assert is_reference(state(writer).activity_timer)
    send(writer.pid, {:timeout, state(writer).activity_timer, :participant_editing_idle})
    refresh(viewer)
    refute has_element?(viewer, cue(@guardian))
    assert has_element?(writer, "[id='participant-input-#{@guardian}'][value='Segundo campo']")

    change(writer, @guardian, "Campo revisado")
    writer |> element("[id='participant-discard-#{@guardian}']") |> render_click()
    refresh(viewer)
    refute has_element?(viewer, cue(@guardian))
    assert Presence.get_by_key(topic, key) == []
  end

  test "two tabs on the same account receive one cue and a save clears only the writing tab" do
    f = enrollment_fixture()
    observer = open(f, second_guardian(f))
    first = open(f, f.parent)
    second = open(f, f.parent)
    change(first, @student, "Texto da primeira aba")
    refresh(second)
    assert has_element?(second, cue(@student))
    change(second, @student, "Texto da segunda aba")
    refresh(observer)
    assert has_element?(observer, "#participant-editing-summary a:only-child")
    first |> form("[id='participant-field-#{@student}']") |> render_submit()
    refresh(observer)
    assert has_element?(observer, cue(@student))
    second |> element("[id='participant-discard-#{@student}']") |> render_click()
    refresh(observer)
    refute has_element?(observer, cue(@student))
  end

  test "an authorized guardian sees no cue for the same field on a different released page" do
    f = enrollment_fixture()

    definition =
      update_in(f.version.definition, ["interface", "pages"], fn pages ->
        family = Enum.find(pages, &(&1["key"] == "family_portal"))
        pages ++ [Map.merge(family, %{"key" => "other_family", "label" => "Outra página"})]
      end)

    {:ok, version} =
      WorkflowCatalog.publish(f.admin, definition, f.version.bindings, f.version.number)

    record = create_record(f.admin, version.workflow_id)
    link(f.admin, f.parent, record.id)
    f = %{f | version: version, enrollment: record}
    observer = second_guardian(f)
    change(open(f, f.parent), @student, "Privado desta página")

    assert {:ok, %{peer_fields: active}} =
             ParticipantPages.presence(observer, version.workflow_id, "family_portal", record.id)

    assert MapSet.member?(active, @student)

    assert {:ok, %{peer_fields: other, editable: allowed}} =
             ParticipantPages.presence(observer, version.workflow_id, "other_family", record.id)

    assert @student in allowed
    assert MapSet.size(other) == 0
  end

  test "a fresh read rejects revoked audience and unreleased fields even with old presence metadata" do
    f = enrollment_fixture()
    observer = second_guardian(f)
    writer = open(f, f.parent)
    viewer = open(f, observer)
    change(writer, @student, "Rascunho protegido")

    get = fn member, ref ->
      ParticipantPages.presence(
        member,
        f.version.workflow_id,
        "family_portal",
        f.enrollment.id,
        ref
      )
    end

    {{:ok, projection}, report} = QueryProbe.capture(fn -> get.(observer, nil) end)
    assert projection.peer_fields == MapSet.new([@student])
    assert report.groups.history.statements == 0
    assert report.groups.documents.statements == 0
    assert {:error, _} = get.(observer, "application.document")

    outsider =
      BuilderFixtures.invite_external(f.admin, "unrelated-#{Ecto.UUID.generate()}@example.test")

    assert {:error, _} = get.(outsider, @student)

    # Simulate a missed permission broadcast. The editor still owns its tab
    # and tracker row when another guardian checks the field again.
    Repo.delete!(f.link)
    assert {:ok, %{peer_fields: refs}} = get.(observer, nil)
    assert MapSet.size(refs) == 0
    refresh(viewer)
    refute has_element?(viewer, cue(@student))
    change(writer, @student, "Edição após revogação")
    assert_redirect(writer, "/o/horizonte/processos")
  end

  defp open(f, member) do
    {:ok, view, _} =
      live(
        login(build_conn(), member),
        ~p"/o/horizonte/processos/#{f.version.workflow_id}/participacao/family_portal/registros/#{f.enrollment.id}"
      )

    view
  end

  defp second_guardian(f) do
    member =
      BuilderFixtures.invite_external(f.admin, "guardian-#{Ecto.UUID.generate()}@example.test")

    link(f.admin, member, f.enrollment.id)
    member
  end

  defp change(view, ref, value),
    do: view |> form("[id='participant-field-#{ref}']", field: %{value: value}) |> render_change()

  defp cue(ref), do: "[id='participant-peer-#{ref}']"
  defp state(view), do: :sys.get_state(view.pid).socket.assigns
  defp refresh(view), do: render_hook(view, "heartbeat", %{})
end
