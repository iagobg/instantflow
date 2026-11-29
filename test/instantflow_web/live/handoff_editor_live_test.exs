defmodule InstantflowWeb.HandoffEditorLiveTest do
  use InstantflowWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Instantflow.IdentityFixtures
  alias Instantflow.WorkflowCatalog.{HandoffAuthoring, Templates}

  test "preview, save and narrow a new handoff without releasing private sections", %{conn: conn} do
    admin = staff_fixture()
    {:ok, draft} = Templates.new(admin, nil, "Revisão de documentos", "form")
    [request] = draft.definition["sections"]

    internal = %{
      request
      | "key" => "internal",
        "label" => "Análise da equipe",
        "fields" => [%{"key" => "comment", "label" => "Parecer interno", "type" => "short_text"}]
    }

    definition = Map.put(draft.definition, "sections", [request, internal])
    {:ok, _} = Templates.save(admin, draft.id, draft.revision, definition, draft.bindings)

    {:ok, editor, _} = live(login(conn, admin), ~p"/o/horizonte/modelos/#{draft.id}")

    editor
    |> form("#authoring-picker", picker: %{collection: "fields", section: "internal"})
    |> render_change()

    assert has_element?(editor, "#picker_section option[value=internal][selected]")
    refute has_element?(editor, "#handoff-preview-family")
    values = %{relationship: "responsavel_legal", access: %{request: "edit", internal: "private"}}

    editor
    |> form("#handoff-form", handoff: values)
    |> render_change(%{"handoff" => %{"access" => %{"_unused_internal" => ""}}})

    assert has_element?(editor, "#handoff-preview-staff", "Motivo interno")
    assert has_element?(editor, "#handoff-preview-family li", "Resumo · Pode corrigir")
    assert has_element?(editor, "#handoff-preview-staff li", "Parecer interno")
    refute has_element?(editor, "#handoff-preview-family", "Parecer interno")
    refute has_element?(editor, "#handoff-preview-family", "Motivo interno")
    assert has_element?(editor, "#pending-form-handoff")
    editor |> form("#handoff-form", handoff: values) |> render_submit()
    refute has_element?(editor, "#pending-form-handoff")
    assert has_element?(editor, "#edit-handoff-solicitar_correcao[aria-pressed=true]")

    editor |> form("#template-metadata", metadata: %{name: "Outro nome"}) |> render_change()

    editor
    |> form("#handoff-form", handoff: %{access: %{request: "read", internal: "private"}})
    |> render_submit()

    assert has_element?(editor, "#pending-form-metadata")
    assert has_element?(editor, "#handoff-preview-family li", "Resumo · Somente leitura")
    {:ok, saved} = Templates.get(admin, draft.id)
    settings = HandoffAuthoring.settings(saved.definition, "solicitar_correcao")
    assert settings["relationship"] == "responsavel_legal"
    assert settings["visible_sections"] == ["request"]
    assert settings["editable_sections"] == []

    editor |> element("#new-handoff") |> render_click()
    refute has_element?(editor, "#handoff-preview-family")
    editor |> element("#edit-handoff-solicitar_correcao") |> render_click()
    assert has_element?(editor, "#handoff-preview-family li", "Resumo · Somente leitura")
  end
end
