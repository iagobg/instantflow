defmodule InstantflowWeb.CuratedMessagesLiveTest do
  use InstantflowWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Instantflow.IdentityFixtures
  alias Instantflow.{CuratedFixtures, Delivery, Participants, BuilderFixtures}
  alias Instantflow.WorkflowCatalog.Templates

  test "ambiguous simulated outcome is resolved explicitly through the shared record page", %{
    conn: conn
  } do
    f = CuratedFixtures.fixture("ambiguous")
    {:ok, released} = CuratedFixtures.release(f)
    id = released["message_id"]
    assert {:ok, %{status: "ambiguous"}} = Delivery.process(1, id)

    {:ok, staff, _} =
      live(
        login(conn, f.admin),
        ~p"/o/horizonte/processos/#{f.version.workflow_id}/registros/#{f.id}"
      )

    staff
    |> form("#resolve-#{id}",
      resolution: %{outcome: "succeeded", reason: "Resultado simulado confirmado"}
    )
    |> render_submit()

    refute has_element?(staff, "#resolve-#{id}")
    assert has_element?(staff, "#communication-controls", "Concluída")
    assert {:ok, _} = Instantflow.WorkflowFixtures.transition(f.admin, f.id, "complete")
  end

  test "common release/retry and recipient inbox expose only the curated snapshot", %{conn: conn} do
    f = CuratedFixtures.fixture()

    {:ok, staff, _} =
      live(
        login(conn, f.admin),
        ~p"/o/horizonte/processos/#{f.version.workflow_id}/registros/#{f.id}"
      )

    assert has_element?(staff, "#release-outcome")
    staff |> form("#release-outcome", release: %{recipient: f.recipient.id}) |> render_submit()
    [message] = Instantflow.Delivery.Curated.inbox(f.recipient, f.version.workflow_id).rows
    assert {:ok, _} = Delivery.process(1, message.id)
    staff |> element("#refresh-request") |> render_click()
    staff |> element("#retry-curated-#{message.id}") |> render_click()
    assert {:ok, _} = Delivery.process(1, message.id)

    {:ok, entry, _} =
      live(login(Phoenix.ConnTest.build_conn(), f.recipient), ~p"/o/horizonte/processos")

    assert has_element?(entry, "#inbox-entry-#{f.version.workflow_id}")
    refute has_element?(entry, "#open-process-#{f.version.workflow_id}")

    {:ok, inbox, _} =
      live(
        login(Phoenix.ConnTest.build_conn(), f.recipient),
        ~p"/o/horizonte/processos/#{f.version.workflow_id}/comunicacoes"
      )

    assert has_element?(inbox, "#message-count", "1 mensagem")
    refute has_element?(inbox, "#message-pages")
    assert has_element?(inbox, "#curated-inbox article dd", "RELEASED-ORIGINAL")
    refute has_element?(inbox, "a[href*='/registros/']")

    assert {:ok, _} =
             Participants.command(
               f.admin,
               BuilderFixtures.participant_command(f.id, f.recipient.id, "revoke", 2)
             )

    Delivery.drain()
    refute has_element?(inbox, "#curated-inbox article")
    assert has_element?(inbox, "#messages-empty")
    refute has_element?(inbox, "#message-count")
    refute has_element?(inbox, "#message-pages")
  end

  test "an inbox returns from its last page when verification changes the visible total", %{
    conn: conn
  } do
    f = CuratedFixtures.fixture()
    {:ok, first} = CuratedFixtures.release(f)

    for n <- 2..26 do
      {:ok, %{"ticket_id" => id}} =
        Instantflow.WorkflowRuntime.command(f.clerk, %{
          "operation" => "create",
          "workflow_id" => f.version.workflow_id,
          "key" => Ecto.UUID.generate()
        })

      {:ok, _} =
        Instantflow.FinanceFixtures.save(f.clerk, id, "request", %{"summary" => "Comunicado #{n}"})

      for {op, revision} <- [{"create", 0}, {"verify", 1}] do
        {:ok, _} =
          Participants.command(
            f.admin,
            BuilderFixtures.participant_command(id, f.recipient.id, op, revision)
          )
      end

      {:ok, _} = CuratedFixtures.release(%{f | id: id})
    end

    path = ~p"/o/horizonte/processos/#{f.version.workflow_id}/comunicacoes"
    {:ok, inbox, _} = live(login(conn, f.recipient), path)
    assert has_element?(inbox, "#message-count", "26 mensagens")
    assert has_element?(inbox, "#messages-page", "Página 1 de 2")
    refute has_element?(inbox, "#messages-previous")
    refute has_element?(inbox, "#messages-#{first["message_id"]}")

    inbox |> element("#messages-next") |> render_click()
    assert_patch(inbox, path <> "?page=2")
    assert has_element?(inbox, "#messages-page", "Página 2 de 2")
    assert has_element?(inbox, "#messages-#{first["message_id"]}")
    refute has_element?(inbox, "#messages-next")

    {:ok, _} =
      Participants.command(
        f.admin,
        BuilderFixtures.participant_command(f.id, f.recipient.id, "revoke", 2)
      )

    send(inbox.pid, :permissions_changed)
    assert has_element?(inbox, "#message-count", "25 mensagens")
    refute has_element?(inbox, "#messages-#{first["message_id"]}")
    refute has_element?(inbox, "#message-pages")
    assert has_element?(inbox, "#curated-inbox article")
  end

  test "delivery-result notifications refresh an inbox without a new record revision", %{
    conn: conn
  } do
    f = CuratedFixtures.fixture()
    {:ok, released} = CuratedFixtures.release(f)
    Delivery.drain()
    Delivery.drain()
    {:ok, data} = Instantflow.WorkflowRuntime.get(f.admin, f.id)

    {:ok, inbox, _} =
      live(
        login(conn, f.recipient),
        ~p"/o/horizonte/processos/#{f.version.workflow_id}/comunicacoes"
      )

    assert has_element?(inbox, "#messages-#{released["message_id"]} p", "Falhou")
    {:ok, _} = Delivery.retry(f.admin, released["message_id"])
    Delivery.drain()
    Delivery.drain()
    assert has_element?(inbox, "#messages-#{released["message_id"]} p", "Concluída")
    assert has_element?(inbox, "#curated-inbox article dd", "RELEASED-ORIGINAL")
    assert {:ok, after_retry} = Instantflow.WorkflowRuntime.get(f.admin, f.id)
    assert after_retry.ticket.revision == data.ticket.revision
  end

  test "typed communication authoring and synthetic preview publish without live record reads", %{
    conn: conn
  } do
    admin = staff_fixture()
    definition = BuilderFixtures.participant_page_definition()

    {:ok, draft} =
      Templates.import(admin, Instantflow.WorkflowCatalog.Interchange.encode(definition))

    {:ok, editor, _} = live(login(conn, admin), ~p"/o/horizonte/modelos/#{draft.id}")

    editor
    |> form("#template-mappings",
      mapping: %{
        roles: %{requester: ["staff"], reviewer: ["admin"], visitor: ["external"]},
        departments: %{responsible: admin.department_id},
        assignment: "responsible"
      }
    )
    |> render_submit()

    editor
    |> form("#authoring-picker", picker: %{collection: "communications"})
    |> render_submit()

    editor
    |> form("#template-item-form",
      item: %{
        key: "notice",
        label: "Aviso selecionado",
        recipient_relationship: "claimant",
        message_fields: ["request.summary"],
        manager_roles: ["reviewer"],
        department_binding: "responsible",
        behavior: "ambiguous"
      }
    )
    |> render_submit()

    assert has_element?(editor, "#edit-communications-root-notice")

    editor
    |> form("#participant-preview-form",
      preview: %{page: "my_packet", role: "visitor", stage: "draft", verified: "false"}
    )
    |> render_submit()

    assert has_element?(editor, "#participant-preview-result[data-authorized='false']")

    editor
    |> form("#participant-preview-form",
      preview: %{page: "my_packet", role: "visitor", stage: "draft", verified: "true"}
    )
    |> render_submit()

    assert has_element?(editor, "#participant-preview-result[data-authorized='true']")

    assert has_element?(
             editor,
             "[id='preview-field-customer_details.description']",
             "Exemplo sintético"
           )

    refute has_element?(editor, "[id='preview-field-customer_details.private_marker']")
    editor |> element("#publish-template") |> render_click()
    editor |> element("#confirm-publish-template") |> render_click()
    {:ok, saved} = Templates.get(admin, draft.id)
    assert saved.published_version_id
  end
end
