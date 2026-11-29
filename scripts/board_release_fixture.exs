defmodule BoardReleaseFixture do
  alias Instantflow.{Access, Identity, IdentityFixtures, WorkflowCatalog, WorkflowFixtures}
  alias Instantflow.Diagnostics.QueryProbe
  alias Instantflow.WorkflowCatalog.Views

  def dense_audit(actor, workflow) do
    original = Application.get_env(:instantflow, :board_actions, true)

    try do
      for enabled <- [true, false], into: %{} do
        Application.put_env(:instantflow, :board_actions, enabled)

        read = fn ->
          board = Views.board(actor, workflow, "board", %{})
          true = board.total == 32 && board.loaded == 10
          true = Enum.all?(board.rows, &(&1.actionable? == enabled))
        end

        {if(enabled, do: :enabled, else: :disabled), samples(read)}
      end
    after
      Application.put_env(:instantflow, :board_actions, original)
    end
  end

  def run(f) do
    # One requester only sees their cases, two department members see all cases,
    # and the read-only department member loses their grant in the browser journey.
    requester = grant(f.admin, f.requester, "teacher")
    reviewer = grant(f.admin, f.reviewer, "head")
    stranger = grant(f.admin, IdentityFixtures.staff_fixture("staff"), "teacher")
    observer = grant(f.admin, IdentityFixtures.staff_fixture("staff"), "counselor")
    observer_grant = Enum.find(observer.grants, &(&1.role == "counselor")).id

    bindings =
      put_in(f.bindings, ["roles"], %{
        "requester" => ["teacher"],
        "reviewer" => ["head"],
        "observer" => ["counselor"]
      })

    definition = definition(f.definition)

    {:ok, empty} =
      WorkflowCatalog.publish(
        f.admin,
        Map.put(definition, "template_key", "release_empty"),
        bindings
      )

    {:ok, archived} = WorkflowCatalog.publish(f.admin, definition, bindings, f.version.number)
    old_id = record(%{f | requester: requester, version: archived}, "Arquivo conferido")

    current_def =
      definition
      |> put_in(["views", Elixir.Access.at(0), "key"], "queue")
      |> put_in(["stages", Elixir.Access.at(11), "label"], "Conferência final")

    {:ok, current} = WorkflowCatalog.publish(f.admin, current_def, bindings, archived.number)
    fixture = %{f | requester: requester, version: current}
    ticket = record(fixture, "Pedido de conferência")

    for index <- 1..11 do
      {:ok, _} = WorkflowFixtures.transition(requester, ticket, "next#{index}")
    end

    hidden_ids =
      for index <- 1..12, do: record(%{fixture | requester: stranger}, "Privado #{index}")

    for index <- 1..11 do
      {:ok, _} = WorkflowFixtures.transition(stranger, hd(hidden_ids), "next#{index}")
    end

    start_refresh_probe(System.fetch_env!("FLOW_CAPTURE_DIR"))
    restricted = measure(requester, current, "queue", %{"stage" => "stage12"}, [ticket])

    # Repeat without the stage restriction: hidden drafts must not affect any
    # stage counts. There is one authorized case across the entire publication.
    true = Views.board(requester, current.workflow_id, "queue", %{}).total == 1

    %{
      scenario: "release",
      organization: requester.organization.slug,
      requester: requester.user.email,
      reviewer: reviewer.user.email,
      observer: observer.user.email,
      admin: f.admin.user.email,
      observer_grant: observer_grant,
      hidden: hidden_ids,
      ticket: ticket,
      shapes: %{
        empty: measure(requester, empty, "archive", %{}, []),
        historical: measure(requester, archived, "archive", %{}, [old_id]),
        restricted: restricted
      }
    }
  end

  # The browser brackets the actual save and all three observing tabs' visible
  # updates. Only aggregate database counters are written to this disposable directory.
  defp start_refresh_probe(dir) do
    Task.start(fn ->
      wait_for(Path.join(dir, "refresh-begin"))

      {:ok, report} =
        QueryProbe.capture(
          fn ->
            File.write!(Path.join(dir, "refresh-ready"), "")
            wait_for(Path.join(dir, "refresh-finished"))
          end,
          scope: :all
        )

      fields = Map.take(report, [:statements, :rows, :binary_bytes, :errors, :elapsed_ms])
      path = Path.join(dir, "refresh.json")
      File.write!(path <> ".tmp", Jason.encode!(fields))
      File.rename!(path <> ".tmp", path)
    end)
  end

  defp wait_for(path) do
    if File.exists?(path) do
      :ok
    else
      receive do
      after
        25 -> wait_for(path)
      end
    end
  end

  defp grant(admin, member, role) do
    {:ok, _} = Access.grant(admin, member.id, member.department_id, role)
    Identity.scope(member.user_id, member.organization_id)
  end

  defp record(fixture, summary) do
    id = WorkflowFixtures.create_ticket(fixture)

    {:ok, _} =
      WorkflowFixtures.save(
        fixture.requester,
        id,
        Map.put(WorkflowFixtures.values(), "summary", summary)
      )

    id
  end

  defp definition(base) do
    stages =
      for i <- 1..15 do
        %{
          "key" => "stage#{i}",
          "label" => "Etapa #{i}",
          "initial" => i == 1,
          "terminal" => i == 15
        }
      end

    prototype = hd(base["transitions"])

    transitions =
      for i <- 1..14 do
        Map.merge(prototype, %{
          "key" => "next#{i}",
          "label" => "Concluir etapa #{i}",
          "from" => "stage#{i}",
          "to" => "stage#{i + 1}",
          "required_fields" => [],
          "actions" => [],
          "actors" =>
            if(i == 12,
              do: [%{"role" => "reviewer", "scope" => "assigned_department"}],
              else: prototype["actors"]
            )
        })
      end

    board = %{
      "key" => "archive",
      "label" => "Quadro de conferência",
      "type" => "board",
      "columns" => ["request.summary", "stage"]
    }

    access = [
      %{
        "role" => "requester",
        "scope" => "requester",
        "read" => true,
        "edit_stages" => ["stage1", "stage12"]
      },
      %{
        "role" => "reviewer",
        "scope" => "assigned_department",
        "read" => true,
        "edit_stages" => ["stage12"]
      },
      %{
        "role" => "observer",
        "scope" => "assigned_department",
        "read" => true,
        "edit_stages" => []
      }
    ]

    base
    |> Map.merge(%{"stages" => stages, "transitions" => transitions, "views" => [board]})
    |> Map.update!(
      "role_requirements",
      &(&1 ++ [%{"key" => "observer", "label" => "Observador"}])
    )
    |> put_in(["sections", Elixir.Access.at(0), "access"], access)
  end

  defp measure(actor, pin, view, filters, ids) do
    filters = Map.put(filters, "version_id", to_string(pin.id))

    read = fn ->
      board = Views.board(actor, pin.workflow_id, view, filters)
      true = board.version.id == pin.id
      true = board.total == length(ids)
      true = Enum.map(board.rows, & &1.id) == ids
    end

    %{
      workflow: pin.workflow_id,
      version: pin.id,
      view: view,
      filters: filters,
      tickets: ids,
      samples: samples(read)
    }
  end

  defp samples(read) do
    read.()

    for _ <- 1..10 do
      Task.async(fn ->
        :erlang.garbage_collect()
        {:memory, start_bytes} = Process.info(self(), :memory)
        {true, report} = QueryProbe.capture(read)
        {:memory, end_bytes} = Process.info(self(), :memory)

        %{
          queries: report.statements,
          rows: report.rows,
          decoded_binary_bytes: report.binary_bytes,
          read_ms: report.elapsed_ms,
          caller_growth_bytes: max(0, end_bytes - start_bytes)
        }
      end)
      |> Task.await()
    end
  end
end
