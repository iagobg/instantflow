defmodule InstantflowWeb.CaseCreationRecoveryTest do
  use InstantflowWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Instantflow.IdentityFixtures
  import Instantflow.WorkflowFixtures
  alias Instantflow.{Repo, WorkflowCatalog, WorkflowRuntime}
  alias Instantflow.WorkflowCatalog.Templates
  alias Instantflow.WorkflowRuntime.{Event, Receipt, Ticket}

  test "a read-only recovery before commit can be retried through another creation screen", %{
    conn: conn
  } do
    f = workflow_fixture()
    key = Ecto.UUID.generate()
    params = %{creation_key: key, request: %{workflow_id: f.version.workflow_id}}
    conn = login(conn, f.requester)
    {:ok, queue, _} = live(conn, ~p"/o/horizonte/solicitacoes")
    render_hook(queue, "recover-creation", params)
    assert_reply(queue, %{status: "unknown"})
    assert Repo.aggregate(Ticket, :count) == 0

    {:ok, process, _} = live(conn, ~p"/o/horizonte/processos/#{f.version.workflow_id}")
    render_hook(process, "record-create", params)
    [ticket] = Repo.all(Ticket)

    assert_redirect(
      process,
      ~p"/o/horizonte/processos/#{f.version.workflow_id}/registros/#{ticket.id}"
    )

    render_hook(queue, "recover-creation", params)
    {path, _} = assert_redirect(queue)
    assert URI.parse(path).path == ~p"/o/horizonte/solicitacoes/#{ticket.id}"
    assert Repo.aggregate(Ticket, :count) == 1
    assert [%{ticket_id: id, operation: "create"}] = Repo.all(Event)
    assert id == ticket.id
    assert [%{ticket_id: ^id, key: ^key}] = Repo.all(Receipt)
  end

  test "the old publication can recover its committed case after a new version is published", %{
    conn: conn
  } do
    f = workflow_fixture()
    {:ok, draft} = Templates.clone(f.admin, f.version.id)
    {:ok, pin} = Templates.publish(f.admin, draft.id, draft.revision)
    key = Ecto.UUID.generate()

    command = %{
      "operation" => "create",
      "workflow_id" => pin.workflow_id,
      "expected_version_id" => pin.id,
      "key" => key
    }

    {:ok, %{"ticket_id" => id}} = WorkflowRuntime.command(f.admin, command)
    {:ok, newer} = Templates.clone(f.admin, pin.id)
    {:ok, _} = Templates.publish(f.admin, newer.id, newer.revision)
    {:ok, editor, _} = live(login(conn, f.admin), ~p"/o/horizonte/modelos/#{draft.id}")
    refute has_element?(editor, "#start-published-record")
    render_hook(editor, "recover-creation", %{creation_key: key})
    assert_redirect(editor, ~p"/o/horizonte/processos/#{pin.workflow_id}/registros/#{id}")
    assert Repo.aggregate(Ticket, :count) == 1
  end

  test "a creator with no section access recovers a handoff without disclosing a ticket ID", %{
    conn: conn
  } do
    f = workflow_fixture()

    definition =
      Map.update!(f.definition, "sections", fn sections ->
        Enum.map(sections, fn section ->
          Map.update!(
            section,
            "access",
            &Enum.reject(&1, fn spec -> spec["role"] == "requester" end)
          )
        end)
      end)

    {:ok, pin} = WorkflowCatalog.publish(f.admin, definition, f.bindings, f.version.number)
    key = Ecto.UUID.generate()

    {:ok, %{"ticket_id" => id}} =
      WorkflowRuntime.command(f.admin, %{
        "operation" => "create",
        "workflow_id" => pin.workflow_id,
        "key" => key
      })

    assert {:error, :not_found} = WorkflowRuntime.get(f.admin, id)
    {:ok, queue, _} = live(login(conn, f.admin), ~p"/o/horizonte/solicitacoes")

    render_hook(queue, "recover-creation", %{
      creation_key: key,
      request: %{workflow_id: pin.workflow_id}
    })

    assert has_element?(queue, "#flash-info", "encaminhado à equipe")
    refute has_element?(queue, "#open-request-#{id}")
    assert Repo.aggregate(Ticket, :count) == 1
  end
end
