defmodule Instantflow.WorkflowRuntime.ProcessBoardSearchTest do
  use Instantflow.DataCase, async: true

  import Instantflow.WorkflowFixtures
  import Instantflow.IdentityFixtures
  alias Instantflow.{Access, Identity, WorkflowCatalog}
  alias Instantflow.WorkflowCatalog.{Views, Workspaces}
  alias Instantflow.WorkflowRuntime.ProcessBoardSearch

  test "historical and newer cases use their own board, stage, readable title and configured card order" do
    f = workflow_fixture()
    sort = %{"field" => "request.summary", "direction" => "asc"}
    old_view = view("old_queue", "board", ["stage", "request.summary"]) |> Map.put("sort", sort)
    old = publish(f, [view("old_list", "table", ["stage", "request.summary"]), old_view])
    old_ids = for i <- 1..27, do: record(old, "Caso #{String.pad_leading(to_string(i), 2, "0")}")
    late = List.last(old_ids)

    new_definition =
      old.definition
      |> Jason.encode!()
      |> String.replace("\"draft\"", "\"entry\"")
      |> Jason.decode!()

    renamed = put_in(new_definition, ["stages", Elixir.Access.at(0), "label"], "Entrada nova")

    current =
      publish(%{old | definition: renamed}, [
        view("new_queue", "table", ["stage", "request.summary"])
      ])

    newest = record(current, "Caso novo menciona ##{late}")
    workflow = old.version.workflow_id

    first = ProcessBoardSearch.search(f.requester, workflow, %{"query" => "cAsO"})
    assert first.total == 28 and first.pages == 2 and length(first.rows) == 25

    assert [
             %{
               id: ^newest,
               view: "derived-new_queue",
               stage: "entry",
               stage_label: "Entrada nova",
               version_number: 3
             }
             | _
           ] = first.rows

    last =
      ProcessBoardSearch.search(f.requester, workflow, %{"query" => "caso", "page" => "999999999"})

    assert last.page == 2 and
             Enum.map(last.rows, & &1.id) == old_ids |> Enum.take(3) |> Enum.reverse()

    assert [%{id: ^late, view: "old_queue", version_number: 2, title: "Caso 27"}] =
             ProcessBoardSearch.search(f.requester, workflow, %{"query" => "##{late}"}).rows

    assert {:ok, %{stage: "draft", view: "old_queue", card_page: 3} = pin} =
             ProcessBoardSearch.locate(f.requester, workflow, late)

    board =
      Views.board(f.requester, workflow, pin.view, %{
        "version_id" => pin.version_id,
        "stage" => pin.stage,
        "column_pages" => %{pin.stage => pin.card_page}
      })

    assert Enum.any?(board.rows, &(&1.id == late))

    assert {:ok, %{stage: "entry", view: "derived-new_queue", card_page: 1}} =
             ProcessBoardSearch.locate(f.requester, workflow, newest, "derived-new_queue")

    assert {:error, :not_found} =
             ProcessBoardSearch.locate(f.requester, workflow, late, "derived-new_queue")

    assert ProcessBoardSearch.search(f.requester, workflow, %{"query" => "%"}).rows == []

    assert ProcessBoardSearch.search(f.requester, workflow, %{"query" => "##" <> to_string(late)}).rows ==
             []
  end

  test "a participant-only case cannot be discovered or located on a staff board" do
    f = Instantflow.EnrollmentFixtures.enrollment_fixture()
    assert {:ok, _} = Instantflow.EnrollmentFixtures.portal(f)
    workflow = f.version.workflow_id
    id = f.enrollment.id

    assert %{rows: [], total: 0} =
             ProcessBoardSearch.search(f.parent, workflow, %{"query" => "##{id}"})

    assert {:error, :not_found} = ProcessBoardSearch.locate(f.parent, workflow, id)
  end

  test "only the bounded title preview reaches the result while the full readable field remains searchable" do
    f = workflow_fixture()
    f = publish(f, [view("long_title", "board", ["request.justification"])])
    id = create_ticket(f)
    text = String.duplicate("á", 95) <> " termo final"
    assert {:ok, _} = save(f.requester, id, Map.put(values(), "justification", text))

    assert [%{id: ^id, title: preview}] =
             ProcessBoardSearch.search(f.requester, f.version.workflow_id, %{
               "query" => "termo final"
             }).rows

    assert preview == String.duplicate("á", 80)
  end

  test "pinned policies gate search values, counts and locating even after grants change" do
    f = Instantflow.CollaborationFixtures.collaborative_fixture()
    queue = view("queue", "board", ["finance.summary", "request.summary", "stage"])
    private = view("finance_only", "table", ["finance.summary"])
    f = publish(f, [private, queue])
    id = record(f, "Dado público")
    {:ok, {_, grant}} = Access.grant(f.admin, f.reviewer.id, f.reviewer.department_id, "finance")
    reviewer = Identity.scope(f.reviewer.user_id, f.reviewer.organization_id)

    assert {:ok, _} =
             Instantflow.FinanceFixtures.save(reviewer, id, "finance", %{
               "summary" => "Privativo Nº 421"
             })

    workflow = f.version.workflow_id

    assert [%{id: ^id, title: "Privativo Nº 421"}] =
             ProcessBoardSearch.search(reviewer, workflow, %{"query" => "privativo"}).rows

    assert %{rows: [], total: 0} =
             ProcessBoardSearch.search(f.requester, workflow, %{"query" => "privativo"})

    assert {:error, :not_found} =
             ProcessBoardSearch.locate(f.requester, workflow, id, "derived-finance_only")

    assert {:ok, %{view: "derived-finance_only"}} =
             ProcessBoardSearch.locate(reviewer, workflow, id, "derived-finance_only")

    {:ok, _} = Access.revoke(f.admin, grant.id)

    assert %{rows: [], total: 0} =
             ProcessBoardSearch.search(reviewer, workflow, %{"query" => "privativo"})

    assert {:error, :not_found} =
             ProcessBoardSearch.locate(reviewer, workflow, id, "derived-finance_only")

    assert [%{title: "Dado público"}] =
             ProcessBoardSearch.search(reviewer, workflow, %{"query" => "##{id}"}).rows

    assert {:error, :not_found} = ProcessBoardSearch.locate(f.requester, workflow + 1, id)

    stranger = staff_fixture("external")

    assert %{rows: [], total: 0} =
             ProcessBoardSearch.search(stranger, workflow, %{"query" => "##{id}"})

    assert {:error, :not_found} = ProcessBoardSearch.locate(stranger, workflow, id)
  end

  test "history-only membership can locate a ticket behind a full batch of newer restricted publications" do
    f = workflow_fixture()
    old = publish(f, [view("original", "table", ["stage", "request.summary"])])
    own = record(old, "Pedido antigo")

    admin_only = %{
      old
      | requester: old.admin,
        bindings: %{
          "roles" => %{"requester" => ["admin"], "reviewer" => ["admin"]},
          "departments" => old.bindings["departments"]
        }
    }

    current =
      Enum.reduce(1..13, admin_only, fn i, pin ->
        version = publish(pin, [view("board#{i}", "board", ["request.summary"])])
        record(version, "Pedido privado")
        version
      end)

    workflow = current.version.workflow_id
    refute Workspaces.get(f.requester, workflow)

    assert %{total: 1, rows: [%{id: ^own, view: "derived-original"}]} =
             ProcessBoardSearch.search(f.requester, workflow, %{"query" => "pedido"})

    assert {:ok, %{view: "derived-original", version_id: old_id}} =
             ProcessBoardSearch.locate(f.requester, workflow, own)

    assert old_id == old.version.id
  end

  defp view(key, type, columns),
    do: %{"key" => key, "label" => key, "type" => type, "columns" => columns}

  defp publish(f, views) do
    definition = Map.put(f.definition, "views", views)
    {:ok, version} = WorkflowCatalog.publish(f.admin, definition, f.bindings, f.version.number)
    %{f | version: version, definition: definition}
  end

  defp record(f, title) do
    id = create_ticket(f)
    assert {:ok, _} = save(f.requester, id, Map.put(values(), "summary", title))
    id
  end
end
