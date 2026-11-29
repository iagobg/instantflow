# Run after migrating a disposable MIX_TEST_PARTITION=_input_* database:
# FLOW_CAPTURE_DIR=/tmp/board-sample MIX_ENV=test mix run --no-start scripts/rehearse_process_board.exs
# For the keyboard regression, set FLOW_BOARD_SCENARIO=keyboard and FLOW_PROBE_PORT=0.
# Then run node test/browser/process_board_keyboard.cjs "$FLOW_CAPTURE_DIR".
# Set FLOW_BOARD_SCENARIO=actions for test/browser/process_board_actions.cjs instead.
alias Instantflow.{Repo, WorkflowFixtures}

config = Application.fetch_env!(:instantflow, Repo)

unless String.starts_with?(config[:database], "instantflow_test_input_"),
  do: raise("Browser fixtures require a disposable instantflow_test_input_* database")

Application.put_env(:instantflow, Repo, Keyword.put(config, :pool, DBConnection.ConnectionPool))
Application.put_env(:instantflow, :delivery_worker, true)

port = String.to_integer(System.get_env("FLOW_PROBE_PORT", "4011"))

endpoint =
  Application.fetch_env!(:instantflow, InstantflowWeb.Endpoint)
  |> Keyword.merge(
    server: true,
    code_reloader: false,
    watchers: [],
    http: [ip: {127, 0, 0, 1}, port: port],
    check_origin: :conn
  )

Application.put_env(:instantflow, InstantflowWeb.Endpoint, endpoint)
{:ok, _} = Application.ensure_all_started(:instantflow)
{:ok, {_address, bound_port}} = InstantflowWeb.Endpoint.server_info(:http)
f = WorkflowFixtures.workflow_fixture()

defmodule ProcessBoardRehearsal do
  alias Instantflow.{BuilderFixtures, WorkflowCatalog, WorkflowFixtures}
  alias Instantflow.WorkflowCatalog.Views

  def performance(f) do
    board = %{
      "key" => "board",
      "label" => "Quadro de casos",
      "type" => "board",
      "columns" => ["stage", "request.summary"],
      "filters" => ["request.summary"]
    }

    definition = Map.put(f.definition, "views", [board])
    {:ok, version} = WorkflowCatalog.publish(f.admin, definition, f.bindings, 1)
    target = %{f | version: version}

    ids = records(target, 32, "Compra")

    for i <- 2..30 do
      BuilderFixtures.install(
        f.admin,
        WorkflowCatalog.Templates.starter("processo_#{i}", "Processo #{i}"),
        %{
          "roles" => %{"requester" => ["staff"], "reviewer" => ["admin"]},
          "departments" => %{"responsible" => f.admin.department_id}
        }
      )
    end

    reader = self()

    :telemetry.attach(
      :ux_board_probe,
      [:instantflow, :repo, :query],
      fn _, _, meta, pid ->
        if self() == pid do
          case meta.result do
            {:ok, %{rows: rows}} when is_list(rows) ->
              send(pid, {:read, length(rows), byte_size(:erlang.term_to_binary(rows))})

            _ ->
              send(pid, {:read, 0, 0})
          end
        end
      end,
      reader
    )

    drain = fn drain, {n, r, b} ->
      receive do
        {:read, rows, bytes} -> drain.(drain, {n + 1, r + rows, b + bytes})
      after
        0 -> %{queries: n, rows: r, decoded_bytes: b}
      end
    end

    samples =
      for _ <- 1..10 do
        {us, result} =
          :timer.tc(fn -> Views.board(f.requester, version.workflow_id, "board", %{}) end)

        true = result.total == 32
        Map.put(drain.(drain, {0, 0, 0}), :read_ms, us / 1000)
      end

    :telemetry.detach(:ux_board_probe)

    %{
      email: f.requester.user.email,
      workflow: version.workflow_id,
      ticket: List.last(ids),
      samples: samples
    }
  end

  def queue_sheets(f) do
    [table] = f.definition["views"]
    board = %{table | "key" => "board", "type" => "board", "label" => "Quadro"}

    # Two publications provide a second page of choices without exceeding a model's view limit.
    for key <- ~w(compras_fila servicos_fila) do
      tables = for n <- 1..13, do: %{table | "key" => "lista_#{n}", "label" => "Lista #{n}"}
      definition = Map.merge(f.definition, %{"template_key" => key, "views" => [board | tables]})
      version = BuilderFixtures.install(f.admin, definition, f.bindings)
      WorkflowFixtures.create_ticket(%{f | version: version})
    end

    %{
      scenario: "queue_sheets",
      organization: f.requester.organization.slug,
      email: f.requester.user.email
    }
  end

  def keyboard(f) do
    # The original publication has a table. Its oldest record appears on
    # search page two and card page three after the newer board is published.
    [oldest | _] = records(f, 27, "Arquivo de compra")

    board = %{
      "key" => "compras",
      "label" => "Quadro de compras",
      "type" => "board",
      "columns" => ["stage", "request.summary"]
    }

    definition =
      f.definition
      |> Map.put("views", [board])
      |> put_in(["stages", Access.at(0), "label"], "Etapa nova")

    {:ok, version} = WorkflowCatalog.publish(f.admin, definition, f.bindings, f.version.number)
    records(%{f | version: version}, 1, "Compra de hoje")

    %{
      scenario: "keyboard",
      email: f.reviewer.user.email,
      peer_email: f.requester.user.email,
      workflow: version.workflow_id,
      organization: f.requester.organization.slug,
      ticket: oldest,
      old_version: f.version.id,
      current_version: version.id
    }
  end

  def actions(f) do
    board = %{
      "key" => "approval",
      "label" => "Quadro de aprovação",
      "type" => "board",
      "columns" => ["stage", "request.summary"]
    }

    definition =
      f.definition
      |> Map.put("views", [board])
      |> Map.update!("transitions", fn edges ->
        Enum.map(edges, fn
          %{"key" => "submit"} = edge ->
            Map.put(edge, "actions", [
              %{"type" => "simulate_notification", "behavior" => "success"}
            ])

          edge ->
            edge
        end)
      end)

    bindings = put_in(f.bindings, ["roles", "reviewer"], ["admin", "staff"])
    {:ok, version} = WorkflowCatalog.publish(f.admin, definition, bindings, f.version.number)
    benchmark = %{f | version: version}
    records(benchmark, 1, "Amostra")
    one_card = action_read(benchmark, 1)
    records(benchmark, 9, "Amostra adicional")
    ten_cards = action_read(benchmark, 10)

    # The browser starts on the new publication with one actionable case.
    {:ok, version} = WorkflowCatalog.publish(f.admin, definition, bindings, version.number)
    [ticket] = records(%{f | version: version}, 1, "Compra para aprovação")

    family = Instantflow.EnrollmentFixtures.enrollment_fixture()

    {:ok, document} =
      Instantflow.EnrollmentFixtures.upload(
        family.parent,
        family.enrollment.id,
        "comprovante.pdf",
        Instantflow.EnrollmentFixtures.pdf()
      )

    {:ok, _} = Instantflow.PrivateDocuments.review(family.admin, document.object_key, true)

    {:ok, _} =
      Instantflow.EnrollmentFixtures.parent_save(
        family,
        Instantflow.EnrollmentFixtures.parent_values(document.object_key)
      )

    %{
      scenario: "actions",
      organization: f.requester.organization.slug,
      workflow: version.workflow_id,
      ticket: ticket,
      requester: f.requester.user.email,
      reviewer: f.reviewer.user.email,
      other_reviewer: f.admin.user.email,
      board_queries: %{one_card: one_card, ten_cards: ten_cards},
      family: %{
        email: family.parent.user.email,
        workflow: family.version.workflow_id,
        page: "family_portal",
        ticket: family.enrollment.id
      }
    }
  end

  defp action_read(f, card_count) do
    read = fn ->
      board =
        Views.board(f.requester, f.version.workflow_id, "approval", %{
          "version_id" => f.version.id
        })

      true = board.loaded == card_count
      true = Enum.all?(board.rows, & &1.actionable?)
    end

    read.()
    handler = {__MODULE__, make_ref()}
    counter = :counters.new(1, [])

    :ok =
      :telemetry.attach(
        handler,
        [:instantflow, :repo, :query],
        &__MODULE__.count_query/4,
        {self(), counter}
      )

    try do
      for _ <- 1..3 do
        :counters.put(counter, 1, 0)
        read.()
        :counters.get(counter, 1)
      end
    after
      :telemetry.detach(handler)
    end
  end

  def count_query(_, _, _, {owner, counter}) when owner == self(),
    do: :counters.add(counter, 1, 1)

  def count_query(_, _, _, _), do: :ok

  defp records(f, count, prefix) do
    for index <- 1..count do
      id = WorkflowFixtures.create_ticket(f)
      values = Map.put(WorkflowFixtures.values(), "summary", "#{prefix} #{index}")
      {:ok, _} = WorkflowFixtures.save(f.requester, id, values)
      id
    end
  end
end

fixture =
  case System.get_env("FLOW_BOARD_SCENARIO", "performance") do
    "creation_retry" ->
      {:ok, draft} = Instantflow.WorkflowCatalog.Templates.clone(f.admin, f.version.id)

      {:ok, pin} =
        Instantflow.WorkflowCatalog.Templates.publish(f.admin, draft.id, draft.revision)

      %{
        scenario: "creation_retry",
        organization: f.admin.organization.slug,
        email: f.admin.user.email,
        workflow: pin.workflow_id,
        draft: draft.id
      }

    "queue_return" ->
      purchase = Instantflow.FinanceFixtures.finance_fixture()

      {:ok, draft} =
        Instantflow.WorkflowCatalog.Templates.clone(purchase.admin, purchase.version.id)

      for n <- 1..28 do
        id = WorkflowFixtures.create_ticket(purchase)

        {:ok, _} =
          Instantflow.FinanceFixtures.save(purchase.requester, id, "request", %{
            "summary" =>
              Enum.at(["Papel para as oficinas", "Tintas para o ateliê"], rem(n, 2)) <>
                " · lote #{n}",
            "justification" => "Material para as aulas",
            "quantity" => n,
            "amount" => n * 4750
          })
      end

      %{
        scenario: "queue_return",
        organization: purchase.admin.organization.slug,
        workflow: purchase.version.workflow_id,
        email: purchase.requester.user.email,
        admin: purchase.admin.user.email,
        draft: draft.id
      }

    "purchase_amounts" ->
      purchase = Instantflow.FinanceFixtures.finance_fixture()
      requester = purchase.requester
      zero = WorkflowFixtures.create_ticket(purchase)

      {:ok, _} =
        Instantflow.FinanceFixtures.save(requester, zero, "request", %{
          "amount" => 0,
          "quantity" => 4
        })

      %{
        scenario: "purchase_amounts",
        email: requester.user.email,
        reviewer: purchase.finance.user.email,
        organization: requester.organization.slug,
        workflow: purchase.version.workflow_id,
        amount: Instantflow.FinanceFixtures.request(purchase, 4750),
        large: Instantflow.FinanceFixtures.request(purchase, 123_456),
        zero: zero,
        missing: WorkflowFixtures.create_ticket(purchase)
      }

    "unsaved" ->
      purchase = Instantflow.FinanceFixtures.finance_fixture()
      ticket = Instantflow.FinanceFixtures.request(purchase)

      {:ok, draft} =
        Instantflow.WorkflowCatalog.Templates.clone(purchase.admin, purchase.version.id)

      %{
        scenario: "unsaved",
        organization: purchase.admin.organization.slug,
        author: purchase.admin.user.email,
        reviewer: purchase.finance.user.email,
        draft: draft.id,
        ticket: ticket
      }

    "order" ->
      operation = Instantflow.OperationsFixtures.operations_fixture()

      # The order picker serves 25 products per page.
      for index <- 1..26 do
        {:ok, _} =
          Instantflow.OperationsFixtures.operation(operation.actor, "save_product", %{
            "name" => "Prato #{index}",
            "category" => "Pratos",
            "price" => 1500,
            "destination" => "Cozinha"
          })
      end

      {:ok, _} =
        Instantflow.OperationsFixtures.operation(operation.actor, "save_product", %{
          "name" => "Água mineral",
          "category" => "Últimos",
          "price" => 400,
          "destination" => "Balcão"
        })

      %{
        scenario: "order",
        workflow: Instantflow.Operations.default_workflow(operation.actor),
        organization: operation.actor.organization.slug,
        email: operation.actor.user.email,
        visit: Instantflow.OperationsFixtures.open_visit(operation)
      }

    "authoring" ->
      %{
        scenario: "authoring",
        organization: f.admin.organization.slug,
        author: f.admin.user.email,
        reviewer: f.reviewer.user.email,
        department: f.admin.department_id
      }

    "release_dense" ->
      Code.require_file("board_release_fixture.exs", __DIR__)
      dense = ProcessBoardRehearsal.performance(f)
      Map.put(dense, :action_audit, BoardReleaseFixture.dense_audit(f.requester, dense.workflow))

    "release" ->
      Code.require_file("board_release_fixture.exs", __DIR__)
      BoardReleaseFixture.run(f)

    "performance" ->
      ProcessBoardRehearsal.performance(f)

    "keyboard" ->
      ProcessBoardRehearsal.keyboard(f)

    "queue_sheets" ->
      ProcessBoardRehearsal.queue_sheets(f)

    "actions" ->
      ProcessBoardRehearsal.actions(f)

    _ ->
      raise "Choose creation_retry, performance, release_dense, release, keyboard, queue_sheets, actions, authoring, unsaved, purchase_amounts, queue_return or order for FLOW_BOARD_SCENARIO"
  end

output = System.fetch_env!("FLOW_CAPTURE_DIR")
File.mkdir_p!(output)
File.write!(Path.join(output, "fixture.json"), Jason.encode!(Map.put(fixture, :port, bound_port)))
IO.puts("UX_FIXTURE_READY")
receive do: (:stop -> :ok)
