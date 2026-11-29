defmodule InstantflowWeb.TemplatesLiveTest do
  use InstantflowWeb.ConnCase, async: true
  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Instantflow.IdentityFixtures
  import Instantflow.WorkflowFixtures
  alias Instantflow.{Repo, WorkflowCatalog.Templates}
  alias Instantflow.WorkflowCatalog.{Draft, Version}

  test "a process name suggests a key and duplicate names create independent drafts", %{
    conn: conn
  } do
    conn = login(conn, staff_fixture())
    {:ok, list, _} = live(conn, ~p"/o/horizonte/modelos")
    list |> form("#new-workflow-form", workflow: %{name: "   "}) |> render_submit()
    assert has_element?(list, "#flash-error", "Informe o nome do processo")
    assert Repo.aggregate(Draft, :count) == 0
    params = %{workflow: %{name: "Aprovação de férias"}}
    list |> form("#new-workflow-form", params) |> render_change()
    assert has_element?(list, "#workflow_key[placeholder=aprovacao_de_ferias]")
    refute has_element?(list, "#workflow_key[required]")
    list |> form("#new-workflow-form", params) |> render_submit()
    first = Repo.one!(Draft)
    assert first.definition["template_key"] == "aprovacao_de_ferias"
    assert_redirect(list, ~p"/o/horizonte/modelos/#{first.id}")

    {:ok, list, _} = live(conn, ~p"/o/horizonte/modelos")

    list
    |> form("#new-workflow-form",
      workflow: %{name: "Segundo", key: first.definition["template_key"]}
    )
    |> render_submit()

    assert has_element?(list, "#flash-error", "Esta chave já existe")
    assert has_element?(list, "#workflow_name[value='Segundo']")

    list
    |> form("#new-workflow-form", workflow: %{name: "Aprovação de férias", key: ""})
    |> render_submit()

    second = Repo.one!(from d in Draft, where: d.id != ^first.id)
    assert_redirect(list, ~p"/o/horizonte/modelos/#{second.id}")
    assert second.workflow_id != first.workflow_id
    assert second.definition["template_key"] =~ ~r/^aprovacao_de_ferias_[a-f0-9]{8}$/
    assert Repo.preload(second, :workflow).workflow.key == second.definition["template_key"]
  end

  test "a publisher without workspace access gets a handoff to the requester role", %{conn: conn} do
    admin = staff_fixture()
    {:ok, draft} = Templates.new(admin, nil, "Triagem", "form")

    bindings = %{
      "roles" => %{"requester" => ["teacher"], "reviewer" => ["staff"]},
      "departments" => %{"responsible" => admin.department_id}
    }

    {:ok, ready} = Templates.save(admin, draft.id, draft.revision, draft.definition, bindings)
    {:ok, version} = Templates.publish(admin, draft.id, ready.revision)
    {:ok, editor, _} = live(login(conn, admin), ~p"/o/horizonte/modelos/#{draft.id}")
    refute has_element?(editor, "#open-published-process")
    assert has_element?(editor, "#published-process-handoff")
    assert has_element?(editor, "#published-reviewers", "Responsável (Colaborador)")
    refute has_element?(editor, "#start-published-record")
    render_click(editor, "start-published-record")
    assert Repo.aggregate(Instantflow.WorkflowRuntime.Ticket, :count) == 0
    assert has_element?(editor, "#published-requesters", "Solicitante")
    assert version.workflow_id == draft.workflow_id
  end

  test "a publication error opens the exact transition editor without discarding another form", %{
    conn: conn
  } do
    f = workflow_fixture()
    {:ok, draft} = Templates.clone(f.admin, f.version.id)
    invalid = put_in(draft.definition, ["transitions", Elixir.Access.at(1), "to"], "missing")
    {:ok, _} = Templates.save(f.admin, draft.id, draft.revision, invalid, draft.bindings)
    {:ok, editor, _} = live(login(conn, f.admin), ~p"/o/horizonte/modelos/#{draft.id}")
    editor |> form("#template-metadata", metadata: %{name: "Nome em edição"}) |> render_change()
    editor |> element("#publication-errors a[href='#item_to']") |> render_click()
    assert has_element?(editor, "#item_key[value='request_correction']")
    assert has_element?(editor, "#metadata_name[value='Nome em edição']")
    editor |> form("#template-item-form", item: %{to: "correction"}) |> render_submit()
    refute has_element?(editor, "#publication-errors a[href='#item_to']")
    assert has_element?(editor, "#pending-form-metadata")
  end

  test "an eligible author opens the first case under the reviewed publication", %{conn: conn} do
    f = workflow_fixture()
    {:ok, draft} = Templates.clone(f.admin, f.version.id)
    {:ok, pin} = Templates.publish(f.admin, draft.id, draft.revision)
    conn = login(conn, f.admin)
    {:ok, editor, _} = live(conn, ~p"/o/horizonte/modelos/#{draft.id}")
    render_change(editor, "dirty", %{"metadata" => %{"name" => "Rascunho anterior"}})
    refute has_element?(editor, "#pending-authoring-forms")
    assert has_element?(editor, "#authoring-save-state", "Versão publicada")
    assert has_element?(editor, "#published-reviewers")
    editor |> form("#start-published-record-form") |> render_submit()
    ticket = Repo.one!(Instantflow.WorkflowRuntime.Ticket)
    assert ticket.workflow_version_id == pin.id
    assert ticket.requester_id == f.admin.user_id
    path = ~p"/o/horizonte/processos/#{pin.workflow_id}/registros/#{ticket.id}"
    assert_redirect(editor, path)
    {:ok, detail, _} = live(conn, path)
    assert has_element?(detail, "#section-heading-request")
  end

  test "an old editor cannot accidentally create a record in a newer publication", %{conn: conn} do
    f = workflow_fixture()
    {:ok, draft} = Templates.clone(f.admin, f.version.id)
    {:ok, second} = Templates.publish(f.admin, draft.id, draft.revision)
    {:ok, editor, _} = live(login(conn, f.admin), ~p"/o/horizonte/modelos/#{draft.id}")
    assert has_element?(editor, "#start-published-record")
    {:ok, newer} = Templates.clone(f.admin, second.id)
    {:ok, _} = Templates.publish(f.admin, newer.id, newer.revision)
    render_click(editor, "start-published-record")
    assert has_element?(editor, "#flash-error")
    refute has_element?(editor, "#start-published-record")
    assert Repo.aggregate(Instantflow.WorkflowRuntime.Ticket, :count) == 0
  end

  test "losing a separate creator grant removes a published author's first-case action", %{
    conn: conn
  } do
    admin = staff_fixture()
    {:ok, {_, grant}} = Instantflow.Access.grant(admin, admin.id, admin.department_id, "teacher")
    {:ok, draft} = Templates.new(admin, nil, "Despacho")

    bindings = %{
      "roles" => %{"requester" => ["teacher"], "reviewer" => ["admin"]},
      "departments" => %{"responsible" => admin.department_id}
    }

    {:ok, saved} = Templates.save(admin, draft.id, draft.revision, draft.definition, bindings)
    {:ok, _} = Templates.publish(admin, draft.id, saved.revision)
    {:ok, editor, _} = live(login(conn, admin), ~p"/o/horizonte/modelos/#{draft.id}")
    assert has_element?(editor, "#start-published-record")
    {:ok, _} = Instantflow.Access.revoke(admin, grant.id)
    refute has_element?(editor, "#start-published-record")
    assert has_element?(editor, "#open-published-process")
    render_click(editor, "start-published-record")
    assert Repo.aggregate(Instantflow.WorkflowRuntime.Ticket, :count) == 0
  end

  test "operational publication goes through the session form", %{conn: conn} do
    f = Instantflow.OperationsFixtures.operations_fixture()
    version = Repo.one!(Version)
    {:ok, draft} = Templates.clone(f.actor, version.id)
    {:ok, pin} = Templates.publish(f.actor, draft.id, draft.revision)
    conn = login(conn, f.actor)
    {:ok, editor, _} = live(conn, ~p"/o/horizonte/modelos/#{draft.id}")
    path = ~p"/o/horizonte/processos/#{pin.workflow_id}/p/overview"
    assert has_element?(editor, "#start-published-service[href='#{path}#open-visit-form']")
    refute has_element?(editor, "#start-published-record")
    {:ok, workspace, _} = live(conn, path)
    assert has_element?(workspace, "#open-visit-form")
    assert Repo.aggregate(Instantflow.WorkflowRuntime.Ticket, :count) == 0
  end

  test "saving one form preserves independent pending forms and blocks publication", %{conn: conn} do
    f = workflow_fixture()
    {:ok, draft} = Templates.clone(f.admin, f.version.id)
    {:ok, editor, _} = live(login(conn, f.admin), ~p"/o/horizonte/modelos/#{draft.id}")

    editor
    |> form("#template-metadata", metadata: %{name: "Nome ainda não salvo"})
    |> render_change()

    editor
    |> form("#interface-page-form", interface_page: %{label: "Página ainda não salva"})
    |> render_change()

    editor |> element("#new-interface-page") |> render_click()
    assert has_element?(editor, "#interface_page_label[value='Página ainda não salva']")
    assert has_element?(editor, "#flash-error")

    editor |> form("#template-metadata", metadata: %{name: "Nome salvo"}) |> render_submit()
    assert has_element?(editor, "#interface_page_label[value='Página ainda não salva']")
    assert has_element?(editor, "#publish-template[disabled]")
    editor |> render_click("review-publication")
    editor |> render_click("publish")
    assert {:ok, current} = Templates.get(f.admin, draft.id)
    assert current.definition["name"] == "Nome salvo"
    assert current.published_version_id == nil

    editor
    |> form("#template-metadata", metadata: %{name: "Outra edição pendente"})
    |> render_change()

    editor |> element("#discard-form-interface_page") |> render_click()
    assert has_element?(editor, "#metadata_name[value='Outra edição pendente']")
    refute has_element?(editor, "#interface_page_label[value='Página ainda não salva']")
    assert has_element?(editor, "#pending-form-metadata")
    refute has_element?(editor, "#pending-form-interface_page")
  end

  test "participant settings retain selections across visibility changes and other saves", %{
    conn: conn
  } do
    f = workflow_fixture()
    {:ok, draft} = Templates.clone(f.admin, f.version.id)
    {:ok, editor, _} = live(login(conn, f.admin), ~p"/o/horizonte/modelos/#{draft.id}")

    assert has_element?(editor, "#page-settlement-settings[hidden]")
    assert has_element?(editor, "#page-access-configure[hidden]")
    assert has_element?(editor, "#finance-page-authoring[hidden]")
    assert has_element?(editor, "#participant-page-settings[hidden]")

    editor
    |> form("#interface-page-form",
      interface_page: %{participant_enabled: "true", participant_visibility: ["requester"]}
    )
    |> render_change()

    refute has_element?(editor, "#participant-page-settings[hidden]")

    editor
    |> form("#interface-page-form", interface_page: %{participant_enabled: "false"})
    |> render_change()

    assert has_element?(editor, "#participant-page-settings[hidden]")

    assert has_element?(
             editor,
             "#interface_page_participant_visibility option[value='requester'][selected]"
           )

    editor
    |> form("#template-metadata", metadata: %{name: "Identificação salva separadamente"})
    |> render_submit()

    assert has_element?(editor, "#pending-form-interface_page")

    editor
    |> form("#interface-page-form", interface_page: %{participant_enabled: "true"})
    |> render_change()

    refute has_element?(editor, "#participant-page-settings[hidden]")

    assert has_element?(
             editor,
             "#interface_page_participant_visibility option[value='requester'][selected]"
           )
  end

  test "preparing another item preserves unsaved identification", %{conn: conn} do
    f = workflow_fixture()
    {:ok, draft} = Templates.clone(f.admin, f.version.id)
    {:ok, editor, _} = live(login(conn, f.admin), ~p"/o/horizonte/modelos/#{draft.id}")

    editor
    |> form("#template-metadata", metadata: %{name: "Identificação pendente"})
    |> render_change()

    editor
    |> form("#authoring-picker", picker: %{collection: "fields", section: "request"})
    |> render_change()

    assert has_element?(editor, "#picker_collection option[value='fields'][selected]")
    assert has_element?(editor, "#metadata_name[value='Identificação pendente']")

    editor
    |> form("#authoring-picker", picker: %{collection: "fields", section: "request"})
    |> render_submit()

    assert has_element?(editor, "#metadata_name[value='Identificação pendente']")
    assert has_element?(editor, "#publish-template[disabled]")

    editor
    |> form("#template-item-form", item: %{key: "quantity", label: "Quantidade"})
    |> render_change()

    editor |> element("#browse-items") |> render_click()

    editor
    |> form("#item-library-filter", item_filter: %{collection: "transitions"})
    |> render_change()

    assert has_element?(
             editor,
             "#item-library:not([hidden]) [phx-value-collection='transitions']"
           )

    refute has_element?(editor, "#template-items [phx-value-collection='fields']")
    editor |> element("#pending-form-item a") |> render_click()
    assert has_element?(editor, "#item-properties:not([hidden]) #item_label[value='Quantidade']")
    assert has_element?(editor, "#pending-form-metadata")
    assert Repo.get!(Draft, draft.id).revision == draft.revision
  end

  test "administrator creates a process, adds typed fields and publishes through keyboard forms",
       %{conn: conn} do
    admin = staff_fixture()
    conn = login(conn, admin)
    {:ok, list, _} = live(conn, ~p"/o/horizonte/modelos")

    list
    |> form("#new-workflow-form", workflow: %{key: "office", name: "Processo de escritório"})
    |> render_submit()

    draft = Repo.one!(Draft)
    assert_redirect(list, "/o/horizonte/modelos/#{draft.id}")
    {:ok, editor, _} = live(conn, ~p"/o/horizonte/modelos/#{draft.id}")
    assert has_element?(editor, "#workflow-graph")
    assert has_element?(editor, "#role-preview")
    assert has_element?(editor, "#template-review #participant-preview-empty")
    refute has_element?(editor, "#participant-preview-form")
    assert has_element?(editor, "#authoring-navigation a[href='#template-review']")
    assert has_element?(editor, "#publication-errors a[href='#mapping-role-requester']")

    assert has_element?(
             editor,
             "#authoring-navigation a[href='#authoring-people'] .editor-issue-count",
             "3 pendências"
           )

    assert has_element?(editor, "#publication-errors a[href='#mapping-department-responsible']")
    editor |> element("#publication-errors a[href='#mapping-role-requester']") |> render_click()
    assert has_element?(editor, "#mapping-role-requester")
    assert has_element?(editor, "#publish-template[disabled]")

    editor
    |> form("#authoring-picker", picker: %{collection: "fields", section: "request"})
    |> render_submit()

    editor
    |> form("#template-item-form",
      item: %{key: "cost", label: "Custo previsto", type: "money", currency: "BRL"}
    )
    |> render_submit()

    assert has_element?(editor, "#items-fields-request-cost")
    assert has_element?(editor, "#item_key[value='cost'][readonly]")
    assert has_element?(editor, "#item_type option[value='money'][selected]")

    editor
    |> form("#template-mappings",
      mapping: %{
        roles: %{requester: ["staff"], reviewer: ["admin"]},
        departments: %{responsible: admin.department_id},
        assignment: "responsible"
      }
    )
    |> render_submit()

    refute has_element?(editor, "#publish-template[disabled]")
    render_click(editor, "move-stage", %{"key" => "missing", "direction" => "up"})
    assert has_element?(editor, "#flash-error")
    editor |> element("#publish-template") |> render_click()
    assert has_element?(editor, "#publication-confirmation")
    assert Repo.aggregate(Version, :count) == 0
    editor |> element("#cancel-publish-template") |> render_click()
    refute has_element?(editor, "#publication-confirmation")
    editor |> element("#publish-template") |> render_click()
    editor |> element("#confirm-publish-template") |> render_click()
    assert Repo.aggregate(Version, :count) == 1

    assert has_element?(
             editor,
             "#open-published-process[href='/o/horizonte/processos/#{draft.workflow_id}']"
           )

    assert has_element?(editor, "#published-requesters", "Solicitante")
    refute has_element?(editor, "#flash-error")
    assert has_element?(editor, "#save-template-item[disabled]")
    editor |> element("#export-draft") |> render_click()
    assert has_element?(editor, "#draft-export-preview")
    assert has_element?(editor, "#download-draft[download='modelo-rascunho.json']")

    assert {:ok, workspace, _html} =
             editor
             |> element("#open-published-process")
             |> render_click()
             |> follow_redirect(conn, ~p"/o/horizonte/processos/#{draft.workflow_id}")

    assert has_element?(workspace, "#process-view-navigation")
  end

  test "stage ordering persists into publication and rejects stale or published edits", %{
    conn: conn
  } do
    f = workflow_fixture()
    {:ok, draft} = Templates.clone(f.admin, f.version.id)
    {:ok, editor, _} = live(login(conn, f.admin), ~p"/o/horizonte/modelos/#{draft.id}")
    {:ok, stale, _} = live(login(conn, f.admin), ~p"/o/horizonte/modelos/#{draft.id}")
    original = draft.definition["stages"]
    first = hd(original)["key"]
    second = Enum.at(original, 1)["key"]
    assert has_element?(editor, "#move-up-stages-root-#{first}[disabled]")
    editor |> element("#move-up-stages-root-#{second}") |> render_click()
    {:ok, saved} = Templates.get(f.admin, draft.id)

    assert Enum.map(saved.definition["stages"], & &1["key"]) ==
             [second, first] ++ Enum.map(Enum.drop(original, 2), & &1["key"])

    assert saved.definition["transitions"] == draft.definition["transitions"]
    assert saved.bindings == draft.bindings
    stale |> element("#move-up-stages-root-#{second}") |> render_click()
    assert has_element?(stale, "#draft-conflict")
    assert {:ok, ^saved} = Templates.get(f.admin, draft.id)
    editor |> element("#publish-template") |> render_click()
    editor |> element("#confirm-publish-template") |> render_click()
    published = Repo.get!(Version, Repo.get!(Draft, draft.id).published_version_id)
    assert published.definition["stages"] == saved.definition["stages"]
    assert has_element?(editor, "#move-down-stages-root-#{second}[disabled]")
    render_click(editor, "move-stage", %{"key" => second, "direction" => "down"})
    assert Repo.get!(Version, published.id) == published
    assert {:ok, %{definition: definition}} = Templates.get(f.admin, draft.id)
    assert definition == published.definition
  end

  test "stage ordering refuses pending form edits and invalid moves without changing the draft",
       %{conn: conn} do
    f = workflow_fixture()
    {:ok, draft} = Templates.clone(f.admin, f.version.id)
    {:ok, editor, _} = live(login(conn, f.admin), ~p"/o/horizonte/modelos/#{draft.id}")
    first = hd(draft.definition["stages"])["key"]
    render_click(editor, "move-stage", %{"key" => first, "direction" => "up"})
    assert {:ok, ^draft} = Templates.get(f.admin, draft.id)
    render_click(editor, "move-stage", %{"key" => first, "direction" => "invalid"})
    assert {:ok, ^draft} = Templates.get(f.admin, draft.id)
    editor |> form("#template-metadata", metadata: %{name: "Edição pendente"}) |> render_change()
    render_click(editor, "move-stage", %{"key" => first, "direction" => "down"})
    assert {:ok, ^draft} = Templates.get(f.admin, draft.id)
    assert has_element?(editor, "#publish-template[disabled]")
    assert has_element?(editor, "#flash-error")
    editor |> form("#template-metadata", metadata: %{name: "Edição corrigida"}) |> render_submit()
    refute has_element?(editor, "#flash-error")
    assert {:ok, saved} = Templates.get(f.admin, draft.id)
    assert saved.definition["name"] == "Edição corrigida"
  end

  test "a new board rejected for empty columns remains editable and can be corrected and published",
       %{conn: conn} do
    f = workflow_fixture()
    {:ok, draft} = Templates.clone(f.admin, f.version.id)
    {:ok, editor, _} = live(login(conn, f.admin), ~p"/o/horizonte/modelos/#{draft.id}")
    editor |> form("#authoring-picker", picker: %{collection: "views"}) |> render_submit()

    editor
    |> form("#template-item-form",
      item: %{key: "rehearsal_board", label: "Quadro do ensaio", type: "board", columns: []}
    )
    |> render_submit()

    assert has_element?(editor, "#flash-error")
    refute has_element?(editor, "#items-views-root-rehearsal_board")
    refute has_element?(editor, "#item_key[readonly]")

    editor
    |> form("#template-item-form",
      item: %{
        key: "rehearsal_board",
        label: "Quadro do ensaio",
        type: "board",
        columns: ["stage", "request.summary"]
      }
    )
    |> render_submit()

    assert has_element?(editor, "#items-views-root-rehearsal_board")
    assert has_element?(editor, "#item_key[readonly]")
    refute has_element?(editor, "#flash-error")
    editor |> element("#publish-template") |> render_click()
    editor |> element("#confirm-publish-template") |> render_click()
    refute has_element?(editor, "#flash-error")
    assert Repo.get!(Draft, draft.id).published_version_id
  end

  test "cloning, comparison and conflicting saves preserve the losing editor's input", %{
    conn: conn
  } do
    f = workflow_fixture()
    {:ok, draft} = Templates.clone(f.admin, f.version.id)
    conn = login(conn, f.admin)
    {:ok, first, _} = live(conn, ~p"/o/horizonte/modelos/#{draft.id}")
    {:ok, second, _} = live(conn, ~p"/o/horizonte/modelos/#{draft.id}")
    first |> form("#template-metadata", metadata: %{name: "Primeira edição"}) |> render_submit()
    second |> form("#template-metadata", metadata: %{name: "Segunda edição"}) |> render_submit()
    assert has_element?(second, "#draft-conflict")
    assert has_element?(second, "#conflict-local-json", "Segunda edição")
    assert has_element?(second, "#conflict-diff")
    assert {:ok, saved} = Templates.get(f.admin, draft.id)
    assert saved.definition["name"] == "Primeira edição"
    second |> element("#reload-draft") |> render_click()
    refute has_element?(second, "#draft-conflict")
    assert has_element?(second, "#template-diff")
    assert has_element?(second, "#metadata_name[value='Primeira edição']")
  end

  test "imports remain drafts, labels are escaped and export is a reviewed explicit action", %{
    conn: conn
  } do
    f = workflow_fixture()
    {:ok, exported} = Templates.export(f.admin, :version, f.version.id)
    {:ok, list, _} = live(login(conn, f.admin), ~p"/o/horizonte/modelos")
    list |> element("#export-version-#{f.version.id}") |> render_click()
    assert has_element?(list, "#export-preview")

    list
    |> form("#import-template-form", import: %{json: exported.json, key: "new_copy"})
    |> render_submit()

    draft = Repo.one!(Draft)
    assert_redirect(list, "/o/horizonte/modelos/#{draft.id}")
    assert draft.published_version_id == nil
    assert draft.bindings == %{"roles" => %{}, "departments" => %{}}
    assert Repo.aggregate(Version, :count) == 1
  end

  test "stage focus highlights its connections without changing the draft or clearing unsaved edits",
       %{conn: conn} do
    f = workflow_fixture()
    {:ok, draft} = Templates.clone(f.admin, f.version.id)
    {:ok, editor, _} = live(login(conn, f.admin), ~p"/o/horizonte/modelos/#{draft.id}")
    editor |> form("#template-metadata", metadata: %{name: "Edição pendente"}) |> render_change()
    editor |> form("#graph-focus-form", graph: %{stage: "review"}) |> render_change()
    assert has_element?(editor, "#graph-nodes .focused")
    assert has_element?(editor, "#graph-edges .dimmed")
    assert has_element?(editor, "#publish-template[disabled]")
    assert {:ok, %{revision: 1}} = Templates.get(f.admin, draft.id)
    editor |> form("#graph-focus-form", graph: %{stage: ""}) |> render_change()
    refute has_element?(editor, "#graph-edges .dimmed")
  end

  test "administrator declares a participant relationship through typed editor controls", %{
    conn: conn
  } do
    admin = staff_fixture()
    {:ok, draft} = Templates.new(admin, "external_service", "Serviço externo")
    {:ok, editor, _} = live(login(conn, admin), ~p"/o/horizonte/modelos/#{draft.id}")
    editor |> form("#authoring-picker", picker: %{collection: "participants"}) |> render_submit()

    editor
    |> form("#template-item-form",
      item: %{
        key: "customer",
        label: "Cliente verificado",
        kind: "external",
        candidate_roles: ["requester"],
        manager_roles: ["reviewer"],
        department_binding: "responsible"
      }
    )
    |> render_submit()

    assert has_element?(editor, "#items-participants-root-customer")
    {:ok, saved} = Templates.get(admin, draft.id)

    assert saved.definition["participants"] == [
             %{
               "key" => "customer",
               "label" => "Cliente verificado",
               "kind" => "external",
               "candidate_roles" => ["requester"],
               "managers" => [
                 %{
                   "role" => "reviewer",
                   "scope" => "workflow_department",
                   "department_binding" => "responsible"
                 }
               ]
             }
           ]

    assert "participants" in saved.definition["capabilities"]

    editor
    |> form("#authoring-picker", picker: %{collection: "access", section: "request"})
    |> render_submit()

    editor |> form("#template-item-form", item: %{scope: "participant"}) |> render_change()

    editor
    |> form("#template-item-form",
      item: %{
        role: "requester",
        scope: "participant",
        relationship: "customer",
        read: true,
        edit_stages: ["draft"]
      }
    )
    |> render_submit()

    assert has_element?(editor, "#items-access-request-requester-participant-customer")

    editor
    |> form("#authoring-picker", picker: %{collection: "fields", section: "request"})
    |> render_submit()

    editor
    |> form("#template-item-form",
      item: %{
        key: "contact",
        label: "Contato",
        type: "directory_reference",
        reference_target: "participant",
        reference_relationship: "customer"
      }
    )
    |> render_submit()

    assert has_element?(editor, "#items-fields-request-contact")
    {:ok, configured} = Templates.get(admin, draft.id)
    field = Enum.find(hd(configured.definition["sections"])["fields"], &(&1["key"] == "contact"))

    assert field["reference"] == %{
             "target" => "participant",
             "relationship" => "customer",
             "cardinality" => "one"
           }

    editor
    |> form("#authoring-picker", picker: %{collection: "fields", section: "request"})
    |> render_submit()

    editor
    |> form("#template-item-form",
      item: %{
        key: "evidence",
        label: "Comprovante",
        type: "attachment",
        document_reviewers: ["reviewer"],
        document_department: "responsible",
        document_max_bytes: "4096",
        document_media_types: ["application/pdf"]
      }
    )
    |> render_submit()

    assert has_element?(editor, "#items-fields-request-evidence")
    {:ok, documents} = Templates.get(admin, draft.id)
    assert "documents" in documents.definition["capabilities"]

    editor
    |> form("#interface-page-form",
      interface_page: %{
        key: "overview",
        label: "Trabalho",
        blocks: ["records", "catalog"],
        close_transition: "complete"
      }
    )
    |> render_submit()

    {:ok, composed} = Templates.get(admin, draft.id)
    assert "participants" in composed.definition["capabilities"]
    assert "operations" in composed.definition["capabilities"]
  end

  test "non-administrators and revoked sessions cannot author or export", %{conn: conn} do
    staff = staff_fixture("staff")

    assert {:error, {:live_redirect, %{to: "/o/horizonte"}}} =
             live(login(conn, staff), ~p"/o/horizonte/modelos")

    admin = staff_fixture()
    token = Instantflow.Identity.create_session(admin.user)

    {:ok, list, _} =
      live(Plug.Test.init_test_session(conn, user_token: token), ~p"/o/horizonte/modelos")

    Instantflow.Identity.delete_session(token)

    list
    |> form("#new-workflow-form", workflow: %{key: "denied", name: "Negado"})
    |> render_submit()

    assert_redirect(list, "/organizacoes")
    assert Repo.aggregate(Draft, :count) == 0
  end

  test "JSON file upload creates a draft and imported labels stay escaped", %{conn: conn} do
    admin = staff_fixture()

    json =
      Instantflow.WorkflowCatalog.Templates.starter("uploaded", "<script>unsafe()</script>")
      |> Jason.encode!()

    {:ok, list, _} = live(login(conn, admin), ~p"/o/horizonte/modelos")

    upload =
      file_input(list, "#import-template-form", :template, [
        %{name: "process.json", content: json, type: "application/json"}
      ])

    render_upload(upload, "process.json")
    list |> form("#import-template-form", import: %{}) |> render_submit()
    draft = Repo.one!(Draft)
    assert_redirect(list, "/o/horizonte/modelos/#{draft.id}")
    {:ok, editor, _} = live(login(conn, admin), ~p"/o/horizonte/modelos/#{draft.id}")
    assert has_element?(editor, "#workflow-editor h1", "<script>unsafe()</script>")
    refute has_element?(editor, "#workflow-editor h1 script")
    assert has_element?(editor, "#publish-template[disabled]")
  end

  test "authored multiple-choice and date/time fields save through ordinary request forms", %{
    conn: conn
  } do
    f = workflow_fixture()
    {:ok, draft} = Templates.clone(f.admin, f.version.id)

    fields = [
      %{
        "key" => "tags",
        "label" => "Marcadores",
        "type" => "multiple_choice",
        "options" => ["A", "B"]
      },
      %{"key" => "scheduled_at", "label" => "Agendamento", "type" => "datetime"}
    ]

    definition =
      Map.update!(draft.definition, "sections", fn [section] ->
        [Map.update!(section, "fields", &(&1 ++ fields))]
      end)

    {:ok, saved} = Templates.save(f.admin, draft.id, 1, definition, draft.bindings)
    {:ok, version} = Templates.publish(f.admin, saved.id, saved.revision)
    ticket = create_ticket(%{f | version: version})
    {:ok, view, _} = live(login(conn, f.requester), ~p"/o/horizonte/solicitacoes/#{ticket}")
    assert has_element?(view, "#section-request-tags[multiple]")

    view
    |> form("#section-form-request",
      section: %{
        summary: "Teste",
        justification: "Fictício",
        tags: ["A", "B"],
        scheduled_at: "2026-10-20T14:00:00-03:00"
      }
    )
    |> render_submit()

    {:ok, data} = Instantflow.WorkflowRuntime.get(f.requester, ticket)
    [section] = data.sections
    assert section.values["tags"] == ["A", "B"]
    assert section.values["scheduled_at"] == "2026-10-20T14:00:00-03:00"
    view |> form("#section-form-request", section: %{tags: []}) |> render_submit()
    {:ok, %{sections: [section]}} = Instantflow.WorkflowRuntime.get(f.requester, ticket)
    assert section.values["tags"] == []
  end
end
