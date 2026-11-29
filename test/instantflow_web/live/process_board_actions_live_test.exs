defmodule InstantflowWeb.ProcessBoardActionsLiveTest do
  use InstantflowWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Instantflow.WorkflowFixtures
  import Instantflow.IdentityFixtures
  alias Instantflow.{Access, Delivery, Repo, WorkflowCatalog, WorkflowRuntime}
  alias Instantflow.WorkflowRuntime.{BoardActions, Event, Receipt}
  import Ecto.Query

  test "the reviewer returns a ticket with its reason and two boards see the confirmed move", %{
    conn: conn
  } do
    f = workflow_fixture()
    id = create_ticket(f)
    assert {:ok, _} = save(f.requester, id, values())
    assert {:ok, _} = transition(f.requester, id, "submit")
    requester = board(conn, f, f.requester)
    reviewer = board(build_conn(), f, f.reviewer)
    reviewer |> element("#board-action-#{id}") |> render_click()
    assert has_element?(reviewer, "#board-review-panel", values()["summary"])
    assert has_element?(reviewer, "#board-review-edge option[value=request_correction]")
    choose(reviewer, "request_correction")
    assert has_element?(reviewer, "#board-review-reason[required]")
    submit(reviewer, "request_correction", "")
    assert has_element?(reviewer, "#board-review-notice", "Informe o motivo")
    submit(reviewer, "request_correction", "Detalhar o custo")
    refute has_element?(reviewer, "#board-review-panel")
    assert has_element?(reviewer, "#board-column-correction #open-process-record-#{id}")
    Delivery.drain()
    assert has_element?(requester, "#board-column-correction #board-action-#{id}")
    requester |> element("#board-action-#{id}") |> render_click()
    choose(requester, "resubmit")
    submit(requester, "resubmit")
    assert has_element?(requester, "#board-column-review #open-process-record-#{id}")

    assert Repo.one(
             from e in Event,
               where: e.ticket_id == ^id and e.operation == "request_correction",
               select: e.reason
           ) == "Detalhar o custo"
  end

  test "a peer correction invalidates the original section snapshot and requires explicit review",
       %{conn: conn} do
    f = workflow_fixture()
    id = create_ticket(f)
    assert {:ok, _} = save(f.requester, id, values())
    first = board(conn, f, f.requester)
    first |> element("#board-action-#{id}") |> render_click()
    choose(first, "submit")
    old_token = token(first)
    assert {:ok, _} = save(f.requester, id, Map.put(values(), "summary", "Valor atualizado"))
    submit(first, "submit")
    assert has_element?(first, "#board-review-notice", "registro mudou")
    assert has_element?(first, "#board-review-panel", "Valor atualizado")
    refute has_element?(first, "#board-review-confirm")
    assert {:ok, %{ticket: %{stage: "draft"}}} = WorkflowRuntime.get(f.requester, id)

    first |> element("#board-review-refresh") |> render_click()
    refute token(first) == old_token

    render_click(first, "board-confirm", %{
      "board_review" => %{"token" => old_token, "edge" => "submit"}
    })

    assert has_element?(first, "#board-column-draft #open-process-record-#{id}")
    choose(first, "submit")
    submit(first, "submit")
    assert has_element?(first, "#board-column-review #open-process-record-#{id}")
  end

  test "a dropped destination with two edges remains a choice; a cancel or forged edge leaves the card in place",
       %{conn: conn} do
    f = workflow_fixture()
    edge = hd(f.definition["transitions"])
    dupe = Map.merge(edge, %{"key" => "alternate", "label" => "Encaminhar por outro caminho"})
    definition = Map.update!(f.definition, "transitions", &(&1 ++ [dupe]))
    {:ok, version} = WorkflowCatalog.publish(f.admin, definition, f.bindings, 1)
    f = %{f | version: version}
    id = create_ticket(f)
    view = board(conn, f, f.requester)
    render_click(view, "board-review", %{"id" => to_string(id), "destination" => "review"})
    assert has_element?(view, "#board-review-edge option[value=submit]")
    assert has_element?(view, "#board-review-edge option[value=alternate]")
    refute has_element?(view, "#board-review-edge option[value=cancel_draft]")
    assert has_element?(view, "#board-review-confirm[disabled]")

    for _ <- 1..2 do
      render_click(view, "reconcile", %{})
      refute has_element?(view, "#board-review-refresh")
    end

    assert {:ok, _} = save(f.requester, id, values())
    render_click(view, "reconcile", %{})
    view |> element("#board-review-refresh") |> render_click()
    assert has_element?(view, "#board-review-edge option[value=alternate]")
    refute has_element?(view, "#board-review-edge option[value=cancel_draft]")

    render_click(view, "board-confirm", %{
      "board_review" => %{"edge" => "cancel_draft", "token" => token(view), "reason" => "Forged"}
    })

    render_click(view, "board-confirm", %{"board_review" => "malformado"})
    render_click(view, "board-review-change", %{"board_review" => false})
    assert has_element?(view, "#board-review-cancel")
    view |> element("#board-review-cancel") |> render_click()
    assert has_element?(view, "#board-column-draft #open-process-record-#{id}")
    refute has_element?(view, "#board-review-panel")
  end

  test "a previously confirmed command is idempotent and receipt access follows the permitted actor and pin" do
    f = workflow_fixture()
    id = create_ticket(f)
    assert {:ok, _} = save(f.requester, id, values())

    {:ok, review} =
      BoardActions.review(f.requester, f.version.workflow_id, f.version.id, "requests", id)

    uuid = Ecto.UUID.generate()
    assert {:ok, result} = BoardActions.confirm(f.requester, review, "submit", "", uuid)
    assert {:ok, ^result} = BoardActions.confirm(f.requester, review, "submit", "", uuid)

    assert Repo.aggregate(
             from(r in Receipt, where: r.ticket_id == ^id and r.key == ^uuid),
             :count
           ) == 1

    assert BoardActions.receipt(
             f.requester,
             f.version.workflow_id,
             f.version.id,
             "requests",
             id,
             uuid
           ) == :confirmed

    assert BoardActions.receipt(
             f.reviewer,
             f.version.workflow_id,
             f.version.id,
             "requests",
             id,
             uuid
           ) == :unknown

    assert BoardActions.receipt(
             f.requester,
             f.version.workflow_id,
             f.version.id,
             "wrong",
             id,
             uuid
           ) == :unknown

    assert {:error, :forbidden} =
             BoardActions.review(
               f.requester,
               f.version.workflow_id + 1,
               f.version.id,
               "requests",
               id
             )
  end

  test "a previously ordinary terminal transition observes a newly attached service owner" do
    f = workflow_fixture()
    id = create_ticket(f)

    {:ok, review} =
      BoardActions.review(f.requester, f.version.workflow_id, f.version.id, "requests", id)

    assert Enum.any?(review.actions, &(&1.id == "cancel_draft"))

    resource =
      Repo.insert!(%Instantflow.Operations.Resource{
        name: "Mesa",
        organization_id: f.admin.organization_id,
        workflow_id: f.version.workflow_id
      })

    now = DateTime.utc_now(:second)

    Repo.insert!(%Instantflow.Operations.Session{
      organization_id: f.admin.organization_id,
      workflow_id: f.version.workflow_id,
      resource_id: resource.id,
      resource_name: resource.name,
      ticket_id: id,
      status: "settled",
      waiter: "Atendente",
      payment_method: "pix",
      opened_at: now,
      settled_at: now,
      business_date: DateTime.to_date(now)
    })

    assert {:error, :forbidden} =
             BoardActions.confirm(
               f.requester,
               review,
               "cancel_draft",
               "Encerrar",
               Ecto.UUID.generate()
             )

    assert {:ok, %{ticket: %{stage: "draft"}}} = WorkflowRuntime.get(f.requester, id)
  end

  test "service closure links to the authorized pinned checkout and cannot run as a card transition",
       %{conn: conn} do
    f = Instantflow.OperationsFixtures.operations_fixture()
    session_id = Instantflow.OperationsFixtures.open_visit(f)
    session = Repo.get!(Instantflow.Operations.Session, session_id)

    {:ok, live, _} =
      live(
        login(conn, f.actor),
        ~p"/o/horizonte/processos/#{session.workflow_id}/p/process-board"
      )

    refute has_element?(live, "[data-board-ticket='#{session.ticket_id}'][draggable=true]")
    live |> element("#board-action-#{session.ticket_id}") |> render_click()
    assert has_element?(live, "#board-review-handoff[href$='/atendimentos/#{session_id}']")
    refute has_element?(live, "#board-review-confirm")

    render_click(live, "board-confirm", %{
      "board_review" => %{"edge" => "settle", "token" => token(live)}
    })

    assert has_element?(live, "#board-column-open #open-process-record-#{session.ticket_id}")
  end

  test "revoking the configured source removes its open review and denies a captured command", %{
    conn: conn
  } do
    f = workflow_fixture()

    {:ok, {_, grant}} =
      Access.grant(f.admin, f.requester.id, f.requester.department_id, "teacher")

    definition =
      f.definition
      |> update_in(["role_requirements"], &(&1 ++ [%{"key" => "reader", "label" => "Leitor"}]))
      |> update_in(["views"], fn views ->
        Enum.map(views, &Map.put(&1, "visibility_roles", ["reader"]))
      end)

    bindings = put_in(f.bindings, ["roles", "reader"], ["teacher"])
    {:ok, version} = WorkflowCatalog.publish(f.admin, definition, bindings, 1)
    f = %{f | version: version}

    id = create_ticket(f)
    assert {:ok, _} = save(f.requester, id, values())

    {:ok, reviewed} =
      BoardActions.review(f.requester, version.workflow_id, version.id, "requests", id)

    view = board(conn, f, f.requester)
    view |> element("#board-action-#{id}") |> render_click()
    original_token = token(view)
    {:ok, _} = Access.revoke(f.admin, grant.id)

    render_click(view, "reconcile", %{})
    refute has_element?(view, "#board-review-panel")
    refute has_element?(view, "#open-process-record-#{id}")

    assert {:error, :forbidden} =
             BoardActions.confirm(f.requester, reviewed, "submit", "", original_token)

    assert {:ok, %{ticket: %{stage: "draft"}}} = WorkflowRuntime.get(f.requester, id)
  end

  test "retiring a reviewed publication removes its actions and keeps the visible card read only",
       %{conn: conn} do
    f = workflow_fixture()
    id = create_ticket(f)
    assert {:ok, _} = save(f.requester, id, values())

    {:ok, reviewed} =
      BoardActions.review(f.requester, f.version.workflow_id, f.version.id, "requests", id)

    view = board(conn, f, f.requester)
    view |> element("#board-action-#{id}") |> render_click()
    original_token = token(view)

    Repo.insert_all("retired_workflow_versions", [
      %{
        version_id: f.version.id,
        organization_id: f.requester.organization_id,
        reason: "Publicação arquivada",
        inserted_at: NaiveDateTime.utc_now(:second)
      }
    ])

    render_click(view, "reconcile", %{})
    refute has_element?(view, "#board-review-panel")
    refute has_element?(view, "#board-action-#{id}")
    assert has_element?(view, "#open-process-record-#{id}")

    assert {:error, :retired_version} =
             BoardActions.confirm(f.requester, reviewed, "submit", "", original_token)

    assert {:ok, %{ticket: %{stage: "draft"}}} = WorkflowRuntime.get(f.requester, id)
  end

  test "a service viewer can read the case without receiving a checkout action", %{conn: conn} do
    f = Instantflow.OperationsFixtures.operations_fixture()
    viewer = staff_fixture("staff")
    v = Instantflow.Operations.workspace(f.actor, Instantflow.Operations.today(f.actor)).version

    definition =
      v.definition
      |> update_in(["role_requirements"], &(&1 ++ [%{"key" => "cashier", "label" => "Caixa"}]))
      |> put_in(["interface", "access"], %{"view" => ["operator"], "operate" => ["cashier"]})

    bindings =
      v.bindings
      |> put_in(["roles", "operator"], ["admin", "staff"])
      |> put_in(["roles", "cashier"], ["admin"])

    {:ok, version} = WorkflowCatalog.publish(f.actor, definition, bindings, 1)
    session_id = Instantflow.OperationsFixtures.open_visit(f)
    session = Repo.get!(Instantflow.Operations.Session, session_id)

    {:ok, view, _} =
      live(login(conn, viewer), ~p"/o/horizonte/processos/#{version.workflow_id}/p/process-board")

    assert has_element?(view, "#open-process-record-#{session.ticket_id}")
    refute has_element?(view, "#board-action-#{session.ticket_id}")
    render_click(view, "board-review", %{"id" => session.ticket_id})
    refute has_element?(view, "#board-review-handoff")
  end

  defp board(conn, f, actor) do
    {:ok, view, _} = live(login(conn, actor), ~p"/o/horizonte/processos/#{f.version.workflow_id}")
    view
  end

  defp choose(view, edge),
    do: view |> form("#board-review-form", board_review: %{edge: edge}) |> render_change()

  defp submit(view, edge, reason \\ nil) do
    params = if reason == nil, do: %{edge: edge}, else: %{edge: edge, reason: reason}
    view |> form("#board-review-form", board_review: params) |> render_submit()
  end

  defp token(view) do
    view
    |> element("#board-review-form input[name='board_review[token]']")
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.filter("input")
    |> LazyHTML.attribute("value")
    |> List.first()
  end
end
