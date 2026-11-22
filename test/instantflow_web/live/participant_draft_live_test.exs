defmodule InstantflowWeb.ParticipantDraftLiveTest do
  use InstantflowWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Instantflow.EnrollmentFixtures
  import Instantflow.IdentityFixtures, only: [login: 2]
  alias Instantflow.PrivateDocuments

  @name "application.student_name"
  @guardian "application.guardian_name"

  test "a participant compares a stale correction, explicitly reapplies it, and submits its saved value" do
    f = enrollment_fixture()
    {:ok, doc} = upload(f.parent, f.enrollment.id, "prova.pdf", pdf())
    {:ok, _} = PrivateDocuments.review(f.admin, doc.object_key, true)
    {:ok, _} = parent_save(f, parent_values(doc.object_key))
    first = open(f)
    second = open(f)

    field(first, @name, "Minha correção") |> render_change()
    assert has_element?(first, "#participant-action-controls[disabled]")
    field(second, @name, "Outra correção") |> render_submit()
    send(first.pid, :reconcile)
    assert has_element?(first, control("conflict", @name), "Outra correção")
    assert has_element?(first, control("conflict", @name), "Minha correção")
    assert has_element?(first, control("save", @name) <> "[disabled]")

    # Exercise the server-side gate even when a client submits a disabled form.
    {:ok, before} = portal(f)

    render_submit(first, "transition", %{
      "action" => %{"edge" => "submit", "revision" => "#{before.revision}"}
    })

    {:ok, blocked} = portal(f)
    assert blocked.revision == before.revision

    # A second update can land between seeing the comparison and confirming it.
    displayed_revision = Enum.find(blocked.fields, &(&1.ref == @name)).revision
    field(second, @name, "Resposta mais recente") |> render_submit()

    render_click(first, "reapply-field", %{
      "ref" => @name,
      "revision" => "#{displayed_revision}",
      "stage_revision" => "#{blocked.stage_revision}"
    })

    assert has_element?(first, control("conflict", @name), "Resposta mais recente")
    assert has_element?(first, control("save", @name) <> "[disabled]")

    first |> element(control("reapply", @name)) |> render_click()
    assert has_element?(first, "#participant-action-controls[disabled]")
    refute has_element?(first, control("conflict", @name))
    first |> form(control("field", @name)) |> render_submit()
    refute has_element?(first, "#participant-action-controls[disabled]")
    assert has_element?(first, "#flash-info", "Alteração salva")
    first |> form("#actions-submit") |> render_submit()
    {:ok, submitted} = portal(f)
    refute Enum.any?(submitted.actions, &(&1.id == "submit"))
    assert Enum.find(submitted.fields, &(&1.ref == @name)).value == "Minha correção"
  end

  test "saving one pending field preserves its sibling draft until saved or explicitly discarded" do
    f = enrollment_fixture()
    view = open(f)
    field(view, @name, "Estudante") |> render_change()
    field(view, @guardian, "Responsável") |> render_change()
    view |> form(control("field", @name)) |> render_submit()
    assert has_element?(view, "#participant-action-controls[disabled]")
    assert has_element?(view, control("input", @guardian) <> "[value='Responsável']")
    refute has_element?(view, control("conflict", @guardian))
    view |> form(control("field", @guardian)) |> render_submit()
    refute has_element?(view, "#participant-action-controls[disabled]")

    field(view, @name, "Versão descartada") |> render_change()
    view |> element(control("discard", @name)) |> render_click()
    assert has_element?(view, control("input", @name) <> "[value='Estudante']")
    {:ok, saved} = portal(f)
    assert Enum.find(saved.fields, &(&1.ref == @guardian)).value == "Responsável"
  end

  test "a remount recovers typed text against its original revisions without a write" do
    f = enrollment_fixture()
    first = open(f)
    params = captured_form(first, @name, "Digitado antes da queda")
    {:ok, _} = parent_save(f, %{"student_name" => "Atualizado"})
    view = open(f)
    render_change(view, "recover-draft", params)
    send(view.pid, :reconcile)
    assert has_element?(view, control("conflict", @name), "Atualizado")
    assert has_element?(view, control("conflict", @name), "Digitado antes da queda")
    {:ok, after_recovery} = portal(f)
    assert Enum.find(after_recovery.fields, &(&1.ref == @name)).value == "Atualizado"

    {:ok, _} = revoke(f)
    assert_redirect(view, "/o/horizonte/processos", 1_000)
  end

  test "recovery retains a pending correction edited back to its original value while offline" do
    f = enrollment_fixture()
    {:ok, _} = parent_save(f, %{"student_name" => "Original"})
    first = open(f)
    field(first, @name, "Correção em andamento") |> render_change()
    original = captured_form(first, @name, "Original")
    {:ok, _} = parent_save(f, %{"student_name" => "Atualizado pela outra aba"})
    remounted = open(f)
    render_change(remounted, "recover-draft", original)
    assert has_element?(remounted, control("conflict", @name), "Atualizado pela outra aba")
    assert has_element?(remounted, control("input", @name) <> "[value='Original']")
    assert has_element?(remounted, "#participant-action-controls[disabled]")
  end

  test "reconciling a lost acknowledgement and retrying its captured form produces one save" do
    f = enrollment_fixture()
    view = open(f)
    params = captured_form(view, @name, "Nome enviado")
    untouched = captured_form(view, @guardian, "")
    field(view, @name, "Nome enviado") |> render_submit()
    {:ok, first_save} = portal(f)
    remounted = open(f)
    render_change(remounted, "recover-draft", untouched)
    render_change(remounted, "recover-draft", params)
    refute has_element?(remounted, "#participant-actions-pending")
    render_submit(remounted, "save", params)
    refute has_element?(remounted, "#flash-error")
    {:ok, replay} = portal(f)
    assert replay.revision == first_save.revision
    assert Enum.find(replay.fields, &(&1.ref == @name)).value == "Nome enviado"
  end

  defp captured_form(view, ref, value) do
    inputs = view |> element(control("field", ref)) |> render() |> LazyHTML.from_fragment()

    read = fn name ->
      inputs
      |> LazyHTML.query("input[name='#{name}']")
      |> LazyHTML.attribute("value")
      |> List.first()
    end

    %{
      "ref" => ref,
      "field" => %{"value" => value},
      "baseline" => read.("baseline"),
      "pending" => read.("pending"),
      "observed" =>
        Map.new(~w(key section_revision stage_revision), &{&1, read.("observed[#{&1}]")})
    }
  end

  defp open(f) do
    path =
      ~p"/o/#{f.parent.organization.slug}/processos/#{f.version.workflow_id}/participacao/family_portal/registros/#{f.enrollment.id}"

    {:ok, view, _} = live(login(build_conn(), f.parent), path)
    view
  end

  defp field(view, ref, value), do: form(view, control("field", ref), field: %{value: value})
  defp control(kind, ref), do: "[id='participant-#{kind}-#{ref}']"
end
