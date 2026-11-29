defmodule InstantflowWeb.ParticipantBoardReviewLiveTest do
  use InstantflowWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Instantflow.EnrollmentFixtures
  import Instantflow.IdentityFixtures, only: [login: 2]
  alias Instantflow.{PrivateDocuments, Repo, WorkflowCatalog}
  alias Instantflow.WorkflowRuntime.{Event, ParticipantPages, Receipt}

  test "a reviewed correction cannot advance after a peer edit; a fresh confirmation moves it once" do
    f = enrollment_fixture()
    {id, pin} = {f.enrollment.id, f.version.id}
    {:ok, document} = upload(f.parent, id, "historico.pdf", pdf())
    {:ok, _} = PrivateDocuments.review(f.admin, document.object_key, true)
    {:ok, _} = parent_save(f, parent_values(document.object_key))
    board = open(f)
    peer = open(f)
    review(board, id)
    assert has_element?(board, "#board-review-panel", "Estudante fictício")
    refute has_element?(board, "#board-review-panel", document.object_key)
    refute has_element?(board, "#board-review-edge", "Documentos")
    old_token = token(board)

    {:ok, _} =
      parent_save(
        f,
        Map.put(parent_values(document.object_key), "student_name", "Alteração concorrente")
      )

    render_hook(board, "reconcile", %{})
    assert has_element?(board, "#board-review-panel", "Alteração concorrente")
    assert has_element?(board, "#board-review-refresh")
    refute has_element?(board, "#board-review-confirm")

    render_submit(board, "board-confirm", %{
      "board_review" => %{"edge" => "submit", "token" => old_token}
    })

    assert has_element?(board, "#board-review-refresh")
    board |> element("#board-review-refresh") |> render_click()
    key = token(board)
    refute old_token == key

    {:ok, snapshot} =
      ParticipantPages.review(f.parent, f.version.workflow_id, "family_portal", pin, id)

    board |> form("#board-review-form") |> render_submit()
    assert has_element?(board, "#flash-info", "Ação confirmada")
    refute has_element?(board, "#board-review-panel")
    assert_push_event(board, "board-command-settled", %{token: ^key})
    render_hook(peer, "reconcile", %{})
    assert has_element?(peer, "#columns-documents #participant-open-#{id}")
    refute has_element?(peer, "#board-action-#{id}")

    render_hook(board, "board-receipt", %{id: id, token: key})
    assert_reply(board, %{confirmed: true})

    assert {:ok, _} =
             ParticipantPages.confirm_review(
               f.parent,
               f.version.workflow_id,
               "family_portal",
               snapshot,
               "submit",
               nil,
               key
             )

    assert length(Repo.all_by(Receipt, ticket_id: id, operation: "transition", key: key)) == 1
    assert length(Repo.all_by(Event, ticket_id: id, operation: "submit")) == 1

    other =
      Instantflow.BuilderFixtures.invite_external(
        f.admin,
        "another-#{Ecto.UUID.generate()}@example.test"
      )

    link(f.admin, other, id)

    assert :unknown =
             ParticipantPages.board_receipt(
               other,
               f.version.workflow_id,
               "family_portal",
               pin,
               id,
               key
             )

    {:ok, _} = revoke(f)

    assert :unknown =
             ParticipantPages.board_receipt(
               f.parent,
               f.version.workflow_id,
               "family_portal",
               pin,
               id,
               key
             )
  end

  test "hidden status, an unlisted field, an unlisted action and operational checkout stay private" do
    f = enrollment_fixture()

    page_index =
      Enum.find_index(f.version.definition["interface"]["pages"], &(&1["key"] == "family_portal"))

    definition = f.version.definition
    submit = Enum.find(definition["transitions"], &(&1["key"] == "submit"))

    end_early =
      Map.merge(submit, %{
        "key" => "finish_early",
        "label" => "Concluir agora",
        "to" => "complete"
      })

    definition =
      definition
      |> update_in(["transitions"], &(&1 ++ [end_early]))
      |> put_in(
        ["interface", "pages", Elixir.Access.at(page_index), "participant", "status"],
        false
      )
      |> put_in(["interface", "pages", Elixir.Access.at(page_index), "participant", "fields"], [
        "application.student_name"
      ])
      |> put_in(["interface", "pages", Elixir.Access.at(page_index), "participant", "actions"], [
        "submit",
        "finish_early"
      ])

    {:ok, pin} =
      WorkflowCatalog.publish(f.admin, definition, f.version.bindings, f.version.number)

    row = create_record(f.admin, pin.workflow_id)
    link(f.admin, f.parent, row.id)

    {:ok, _} =
      staff_save(f.parent, row.id, "application", %{
        "student_name" => "Permitido",
        "guardian_name" => "SEGREDO DA SEÇÃO"
      })

    board = open(f, pin)
    review(board, row.id)
    assert has_element?(board, "#board-review-panel", "Permitido")
    refute has_element?(board, "#board-review-panel", "SEGREDO DA SEÇÃO")
    refute has_element?(board, "#board-review-panel", "Etapa atual")
    refute has_element?(board, "#board-review-panel", "→")
    refute has_element?(board, "#board-review-edge option[value=correct]")
    assert has_element?(board, "#board-review-edge option[value=finish_early]")

    render_hook(board, "board-targets", %{id: row.id})
    assert_reply(board, %{destinations: []})
    render_hook(board, "board-review", %{id: row.id, destination: "complete"})
    refute has_element?(board, "#board-review-panel")
    assert_push_event(board, "board-focus-ticket", %{id: id})
    assert id == row.id

    {:ok, before} =
      ParticipantPages.review(f.parent, pin.workflow_id, "family_portal", pin.id, row.id)

    insert_service_session(f, pin, row)

    assert {:error, :forbidden} =
             ParticipantPages.confirm_review(
               f.parent,
               pin.workflow_id,
               "family_portal",
               before,
               "finish_early",
               nil,
               Ecto.UUID.generate()
             )

    review(board, row.id)
    refute has_element?(board, "#board-review-edge option[value=finish_early]")
    assert has_element?(board, "#board-review-edge option[value=submit]")
  end

  test "a delegated participant reviewer returns a ticket with a reason and its family resubmits to the pinned stage" do
    f = enrollment_fixture()
    definition = f.version.definition
    delegate = %{"role" => "guardian", "scope" => "participant", "relationship" => "reader"}

    relation =
      hd(definition["participants"])
      |> Map.merge(%{"key" => "reader", "label" => "Revisor delegado"})

    family = Enum.find(definition["interface"]["pages"], &(&1["key"] == "family_portal"))

    reviewer_page =
      family
      |> Map.merge(%{"key" => "reader_portal", "label" => "Revisão delegada"})
      |> put_in(["participant", "audience"], [delegate])
      |> put_in(["participant", "actions"], ["correct"])
      |> put_in(["participant", "fields"], ["application.student_name"])
      |> put_in(["participant", "documents"], [])
      |> put_in(["participant", "messages"], [])

    definition =
      definition
      |> update_in(["participants"], &(&1 ++ [relation]))
      |> update_in(["interface", "pages"], &(&1 ++ [reviewer_page]))
      |> update_in(["sections"], fn sections ->
        Enum.map(sections, fn
          %{"key" => "application"} = section ->
            update_in(
              section["access"],
              &(&1 ++ [Map.merge(delegate, %{"read" => true, "edit_stages" => []})])
            )

          section ->
            section
        end)
      end)
      |> update_in(["transitions"], fn edges ->
        Enum.map(edges, fn
          %{"key" => "correct"} = edge -> update_in(edge["actors"], &(&1 ++ [delegate]))
          edge -> edge
        end)
      end)

    {:ok, pin} =
      WorkflowCatalog.publish(f.admin, definition, f.version.bindings, f.version.number)

    row = create_record(f.admin, pin.workflow_id)
    link(f.admin, f.parent, row.id)

    reviewer =
      Instantflow.BuilderFixtures.invite_external(
        f.admin,
        "reader-#{Ecto.UUID.generate()}@example.test"
      )

    grant = fn op, rev ->
      Instantflow.Participants.command(
        f.admin,
        relationship_command(row.id, reviewer.id, op, rev) |> Map.put("relationship", "reader")
      )
    end

    {:ok, linked} = grant.("create", 0)
    {:ok, _} = grant.("verify", linked["revision"])
    {:ok, document} = upload(f.parent, row.id, "comprovante.pdf", pdf())
    {:ok, _} = PrivateDocuments.review(f.admin, document.object_key, true)
    {:ok, _} = staff_save(f.parent, row.id, "application", parent_values(document.object_key))
    {:ok, _} = parent_submit(%{f | enrollment: row, version: pin})

    family_board = open(f, pin)
    refute has_element?(family_board, "#board-action-#{row.id}")

    {:ok, reader, _} =
      live(
        login(build_conn(), reviewer),
        ~p"/o/#{reviewer.organization.slug}/processos/#{pin.workflow_id}/participacao/reader_portal"
      )

    review(reader, row.id)
    assert has_element?(reader, "#board-review-edge option[value=correct]")
    refute has_element?(reader, "#board-review-panel", "Responsável fictício")

    reader
    |> form("#board-review-form",
      board_review: %{
        reason: "Divergência no cadastro interno.",
        family_instruction: "Confirme a grafia do nome."
      }
    )
    |> render_submit()

    assert has_element?(reader, "#columns-correction #participant-open-#{row.id}")

    assert %{reason: "Divergência no cadastro interno.", actor_id: actor} =
             Repo.get_by!(Event, ticket_id: row.id, operation: "correct")

    assert actor == reviewer.user_id
    render_hook(family_board, "reconcile", %{})
    review(family_board, row.id)
    assert has_element?(family_board, "#board-review-edge option[value=resubmit]")
    family_board |> form("#board-review-form") |> render_submit()
    render_hook(reader, "reconcile", %{})
    assert has_element?(reader, "#columns-documents #participant-open-#{row.id}")
    assert has_element?(family_board, "#columns-documents #participant-open-#{row.id}")
  end

  test "two permitted actions to a released destination require a choice, and the confirmed reason enters history" do
    f = enrollment_fixture()
    definition = f.version.definition
    submit = Enum.find(definition["transitions"], &(&1["key"] == "submit"))

    alternative =
      Map.merge(submit, %{
        "key" => "submit_reason",
        "label" => "Enviar com observação",
        "require_reason" => true
      })

    pages =
      Enum.map(definition["interface"]["pages"], fn
        %{"key" => "family_portal"} = page ->
          update_in(page, ["participant", "actions"], &(&1 ++ ["submit_reason"]))

        page ->
          page
      end)

    definition =
      definition
      |> put_in(["interface", "pages"], pages)
      |> update_in(["transitions"], &(&1 ++ [alternative]))

    {:ok, pin} =
      WorkflowCatalog.publish(f.admin, definition, f.version.bindings, f.version.number)

    [target, source] =
      for _ <- 1..2 do
        row = create_record(f.admin, pin.workflow_id)
        link(f.admin, f.parent, row.id)
        {:ok, document} = upload(f.parent, row.id, "comprovante.pdf", pdf())
        {:ok, _} = PrivateDocuments.review(f.admin, document.object_key, true)
        {:ok, _} = staff_save(f.parent, row.id, "application", parent_values(document.object_key))
        row
      end

    {:ok, _} = parent_submit(%{f | enrollment: target, version: pin})
    board = open(f, pin)

    narrowed =
      ~p"/o/#{f.parent.organization.slug}/processos/#{pin.workflow_id}/participacao/family_portal?#{%{"version_id" => pin.id, "stage" => "draft"}}"

    {:ok, single, _} = live(login(build_conn(), f.parent), narrowed)
    refute has_element?(single, "#participant-card-#{source.id}[draggable=true]")
    render_hook(single, "board-targets", %{id: source.id})
    assert_reply(single, %{destinations: []})
    render_hook(single, "board-review", %{id: source.id, destination: "documents"})
    refute has_element?(single, "#board-review-panel")
    assert has_element?(board, "#participant-card-#{source.id}[draggable=true]")
    render_hook(board, "board-targets", %{id: source.id})
    assert_reply(board, %{destinations: ["documents"]})
    render_hook(board, "board-review", %{id: source.id, destination: "documents"})
    assert has_element?(board, "#board-review-confirm[disabled]")
    form(board, "#board-review-form", board_review: %{edge: "submit_reason"}) |> render_change()

    form(board, "#board-review-form", board_review: %{reason: "Conferi as informações."})
    |> render_submit()

    refute has_element?(board, "#board-review-panel")
    assert has_element?(board, "#columns-documents #participant-open-#{source.id}")

    assert %{reason: "Conferi as informações."} =
             Repo.get_by!(Event, ticket_id: source.id, operation: "submit_reason")
  end

  test "reasons and runtime preconditions are enforced; revocation clears a pending review" do
    f = enrollment_fixture()

    definition =
      update_in(f.version.definition, ["transitions"], fn edges ->
        Enum.map(edges, fn edge ->
          if edge["key"] == "submit", do: Map.put(edge, "require_reason", true), else: edge
        end)
      end)

    {:ok, pin} =
      WorkflowCatalog.publish(f.admin, definition, f.version.bindings, f.version.number)

    row = create_record(f.admin, pin.workflow_id)
    rel = link(f.admin, f.parent, row.id)
    board = open(f, pin)
    review(board, row.id)
    assert has_element?(board, "#board-review-reason")
    board |> form("#board-review-form") |> render_submit()
    assert has_element?(board, "#board-review-notice", "Informe o motivo")

    board
    |> form("#board-review-form", board_review: %{reason: "Solicitação da família"})
    |> render_submit()

    assert has_element?(board, "#board-review-notice")
    assert Repo.all_by(Event, ticket_id: row.id, operation: "submit") == []

    {:ok, captured} =
      ParticipantPages.review(f.parent, pin.workflow_id, "family_portal", pin.id, row.id)

    {:ok, _} =
      Instantflow.Participants.command(
        f.admin,
        relationship_command(row.id, f.parent.id, "revoke", rel.revision)
      )

    render_hook(board, "reconcile", %{})
    refute has_element?(board, "#board-review-panel")
    refute has_element?(board, "#board-action-#{row.id}")

    assert {:error, _} =
             ParticipantPages.confirm_review(
               f.parent,
               pin.workflow_id,
               "family_portal",
               captured,
               "submit",
               "motivo",
               Ecto.UUID.generate()
             )

    assert Repo.all_by(Event, ticket_id: row.id, operation: "submit") == []
  end

  defp open(f, pin \\ nil) do
    path =
      ~p"/o/#{f.parent.organization.slug}/processos/#{f.version.workflow_id}/participacao/family_portal"

    {:ok, view, _} =
      live(
        login(build_conn(), f.parent),
        if(pin, do: path <> "?version_id=#{pin.id}", else: path)
      )

    view
  end

  defp review(view, id), do: view |> element("#board-action-#{id}") |> render_click()

  defp token(view),
    do:
      view
      |> element("#board-review-form input[name='board_review[token]']")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("input")
      |> LazyHTML.attribute("value")
      |> hd()

  defp insert_service_session(f, pin, row) do
    resource =
      Repo.insert!(%Instantflow.Operations.Resource{
        organization_id: f.admin.organization_id,
        workflow_id: pin.workflow_id,
        name: "Recurso de teste"
      })

    Repo.insert!(%Instantflow.Operations.Session{
      organization_id: f.admin.organization_id,
      workflow_id: pin.workflow_id,
      ticket_id: row.id,
      resource_id: resource.id,
      resource_name: resource.name,
      waiter: "Teste",
      business_date: Date.utc_today(),
      status: "open",
      opened_at: DateTime.utc_now(:second)
    })
  end
end
