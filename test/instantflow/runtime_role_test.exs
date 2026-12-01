defmodule Instantflow.RuntimeRoleTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  import Instantflow.WorkflowFixtures, only: [definition_fixture: 0]

  alias Instantflow.{
    Repo,
    OperatorRepo,
    Identity,
    Tenant,
    WorkflowCatalog,
    WorkflowRuntime,
    Delivery
  }

  alias Instantflow.Identity.{Department, Membership, Organization, User}

  setup_all do
    config = OperatorRepo.config() |> Keyword.take([:username, :password, :hostname, :port])

    control =
      start_supervised!(
        Supervisor.child_spec({Postgrex, config ++ [database: "postgres"]}, id: :control)
      )

    database = "instantflow_isolation_#{System.unique_integer([:positive])}"
    Postgrex.query!(control, "CREATE DATABASE #{database} TEMPLATE template0 ENCODING 'UTF8'")

    owner =
      start_supervised!(
        {OperatorRepo, [name: :isolation_operator, database: database, pool_size: 2]}
      )

    OperatorRepo.put_dynamic_repo(owner)

    Ecto.Migrator.run(
      OperatorRepo,
      Application.app_dir(:instantflow, "priv/repo/migrations"),
      :up,
      all: true,
      log: false
    )

    runtime =
      start_supervised!(
        {Repo,
         [
           name: :isolation_runtime,
           database: database,
           username: "instantflow_runtime",
           password: System.get_env("RUNTIME_DB_PASSWORD", "instantflow-runtime-local-only"),
           pool: DBConnection.ConnectionPool,
           pool_size: 4
         ]}
      )

    on_exit(fn ->
      # Only this generated, disposable test database is cleaned up; ordinary rollback never deletes a tenant.
      {:ok, connection} = Postgrex.start_link(config ++ [database: "postgres"])
      Postgrex.query!(connection, "DROP DATABASE IF EXISTS #{database} WITH (FORCE)")
      GenServer.stop(connection)
    end)

    %{owner: owner, runtime: runtime, database: database, owner_config: config}
  end

  setup context do
    OperatorRepo.put_dynamic_repo(context.owner)
    Repo.put_dynamic_repo(context.runtime)
    suffix = System.unique_integer([:positive])
    a = OperatorRepo.insert!(%Organization{slug: "a-#{suffix}", name: "Escola Exemplo"})
    b = OperatorRepo.insert!(%Organization{slug: "b-#{suffix}", name: "Escola Exemplo"})
    da = OperatorRepo.insert!(%Department{organization_id: a.id, name: "Secretaria"})
    db = OperatorRepo.insert!(%Department{organization_id: b.id, name: "Secretaria"})

    user =
      OperatorRepo.insert!(
        User.changeset(%User{email: "shared#{suffix}@escola.example"}, %{
          name: "Pessoa Compartilhada",
          password: "fictional-password-123"
        })
      )

    OperatorRepo.insert!(%Membership{
      organization_id: a.id,
      user_id: user.id,
      department_id: da.id,
      role: "admin"
    })

    OperatorRepo.insert!(%Membership{
      organization_id: b.id,
      user_id: user.id,
      department_id: db.id,
      role: "staff"
    })

    a_scope = Identity.scope(user.id, a.id)
    b_scope = Identity.scope(user.id, b.id)

    bindings = %{
      "roles" => %{"requester" => ["admin", "staff"], "reviewer" => ["staff"]},
      "departments" => %{"review_department" => da.id}
    }

    {:ok, version} = WorkflowCatalog.publish(a_scope, definition_fixture(), bindings)

    {:ok, result} =
      WorkflowRuntime.command(a_scope, %{
        "operation" => "create",
        "key" => "first",
        "workflow_id" => version.workflow_id
      })

    Map.merge(context, %{
      a: a,
      b: b,
      a_scope: a_scope,
      b_scope: b_scope,
      version: version,
      ticket_id: result["ticket_id"]
    })
  end

  test "catalog generations follow committed publications and are read-only and tenant scoped",
       c do
    generation = fn scope ->
      Tenant.read_context(scope, &Tenant.context_scope!(&1).organization.catalog_generation)
    end

    assert generation.(c.a_scope) == 1
    assert generation.(c.b_scope) == 0
    assert Repo.query!("SELECT * FROM workflow_catalog_generations").rows == []

    assert {:error, %Postgrex.Error{postgres: %{code: :insufficient_privilege}}} =
             Repo.query("UPDATE workflow_catalog_generations SET generation = 0")

    # Use a separate reader: the existing user FOR UPDATE intentionally conflicts
    # with the publisher foreign key's key-share lock, independently of navigation.
    reader_user =
      OperatorRepo.insert!(
        User.changeset(%User{email: "catalog-reader-#{c.a.id}@example.test"}, %{
          name: "Catalog reader",
          password: "fictional-password-123"
        })
      )

    OperatorRepo.insert!(%Membership{
      organization_id: c.a.id,
      user_id: reader_user.id,
      department_id: c.a_scope.department_id,
      role: "staff"
    })

    reader = Identity.scope(reader_user.id, c.a.id)

    connection =
      start_supervised!(
        Supervisor.child_spec({Postgrex, c.owner_config ++ [database: c.database]},
          id: :catalog_writer
        )
      )

    insert = """
    INSERT INTO workflow_versions
      (organization_id,workflow_id,number,definition,bindings,published_by_id,inserted_at,updated_at)
    SELECT organization_id,workflow_id,$2,definition,bindings,published_by_id,now(),now()
    FROM workflow_versions WHERE id=$1
    """

    Postgrex.query!(connection, "BEGIN")
    Postgrex.query!(connection, insert, [c.version.id, 2])
    assert generation.(reader) == 1
    Postgrex.query!(connection, "COMMIT")
    assert generation.(c.a_scope) == 2

    Postgrex.query!(connection, "BEGIN")
    Postgrex.query!(connection, insert, [c.version.id, 3])
    Postgrex.query!(connection, "ROLLBACK")
    assert generation.(c.a_scope) == 2
    assert generation.(c.b_scope) == 0

    assert {:ok, []} =
             Tenant.raw(c.b.id, fn ->
               Repo.query!("SELECT * FROM workflow_catalog_generations").rows
             end)

    assert [[true, ["search_path=pg_catalog"], false]] =
             Repo.query!("""
             SELECT prosecdef, proconfig,
               EXISTS(SELECT FROM aclexplode(proacl) a WHERE a.grantee=0 AND a.privilege_type='EXECUTE')
             FROM pg_proc WHERE oid='public.advance_workflow_catalog_generation()'::regprocedure
             """).rows
  end

  test "read contexts expire after rollback and preserve tenant isolation on connection reuse",
       c do
    owner = self()

    assert :denied ==
             Tenant.read_context(
               c.a_scope,
               fn context ->
                 send(owner, {:context, context})
                 assert Tenant.context_scope!(context).organization_id == c.a.id
                 assert Repo.get(Instantflow.WorkflowRuntime.Ticket, c.ticket_id)

                 Tenant.read_context(c.b_scope, fn _ -> flunk("cross-tenant context accepted") end)
               end,
               :denied
             )

    assert_receive {:context, expired}

    Tenant.read_context(c.b_scope, fn context ->
      assert_raise ArgumentError, fn -> Tenant.context_scope!(expired) end
      assert Tenant.context_scope!(context).organization_id == c.b.id
      refute Repo.get(Instantflow.WorkflowRuntime.Ticket, c.ticket_id)
    end)

    assert Repo.query!(
             "SELECT NULLIF(current_setting('instantflow.organization_id', true), ''), current_user"
           ).rows ==
             [[nil, "instantflow_runtime"]]

    assert {:ok, _} = WorkflowRuntime.get(c.a_scope, c.ticket_id)
  end

  @tag :read_lock
  test "two reads by the same membership overlap on independent connections", c do
    overlapping_reads(c, [c.a_scope, c.a_scope], &Tenant.context_scope!(&1).id)
  end

  @tag :read_lock
  test "one identity can read two organizations concurrently", c do
    overlapping_reads(c, [c.a_scope, c.b_scope], &Tenant.context_scope!(&1).organization_id)
  end

  @tag :read_lock
  test "different authorized readers share a consistent record snapshot", c do
    {id, _} = collaborative_ticket(c)
    peer = reviewer(c, "concurrent-read")

    results =
      overlapping_reads(c, [c.a_scope, peer], fn context ->
        {ticket, _version} = Instantflow.WorkflowRuntime.RecordRead.fetch!(context, id)
        {ticket.id, ticket.revision}
      end)

    assert results == [{id, 1}, {id, 1}]
  end

  @tag :read_lock
  test "metadata-only document pages overlap for different authorized actors", c do
    {id, _} = collaborative_ticket(c)
    peer = reviewer(c, "document-read")

    results =
      overlapping_reads(c, [c.a_scope, peer], fn context ->
        Instantflow.PrivateDocuments.list_page(Tenant.context_scope!(context), id)
      end)

    assert results == [%{rows: [], next_cursor: nil}, %{rows: [], next_cursor: nil}]
  end

  @tag :read_lock
  test "a record snapshot blocks a concurrent writer until the read finishes", c do
    {id, data} = collaborative_ticket(c)
    peer = reviewer(c, "snapshot-write")

    {reader, tag} =
      held_read(c, c.a_scope, fn context ->
        {ticket, _} = Instantflow.WorkflowRuntime.RecordRead.fetch!(context, id)
        ticket.revision
      end)

    assert_receive {:read_held, ^tag, _}, 5000
    supervisor = start_supervised!(Task.Supervisor)

    writer =
      Task.Supervisor.async_nolink(supervisor, fn ->
        Repo.put_dynamic_repo(c.runtime)

        WorkflowRuntime.command(
          peer,
          Instantflow.CollaborationFixtures.section_command(data, "request", %{
            "summary" => "After the snapshot"
          })
        )
      end)

    observer =
      start_supervised!(
        Supervisor.child_spec({Postgrex, c.owner_config ++ [database: c.database]},
          id: :snapshot_write_observer
        )
      )

    try do
      assert wait_for_waiters(observer, c.database, 1, 1000)
    after
      send(reader.pid, :release_read)
    end

    assert Task.await(reader) == 1
    assert {:ok, _} = Task.await(writer)
    assert {:ok, final} = WorkflowRuntime.get(c.a_scope, id)
    assert final.ticket.revision == 2

    assert Enum.find(final.sections, &(&1.key == "request")).values["summary"] ==
             "After the snapshot"
  end

  @tag :read_lock
  test "a composed read inside a write transaction retains write locks for later mutation", c do
    {id, data} = collaborative_ticket(c)
    writer_scope = reviewer(c, "nested-writer")
    reader_scope = reviewer(c, "nested-reader")
    parent = self()
    supervisor = start_supervised!(Task.Supervisor)

    writer =
      Task.Supervisor.async_nolink(supervisor, fn ->
        Repo.put_dynamic_repo(c.runtime)

        Tenant.transaction(c.a_scope, fn _ ->
          assert {:ok, _} = Instantflow.WorkflowRuntime.RecordProjection.load(writer_scope, id)
          send(parent, :nested_write_read_held)

          receive do
            :continue_write ->
              WorkflowRuntime.command(
                writer_scope,
                Instantflow.CollaborationFixtures.section_command(data, "request", %{
                  "summary" => "Read then written in one transaction"
                })
              )
          after
            15_000 -> Repo.rollback(:barrier_timeout)
          end
        end)
      end)

    assert_receive :nested_write_read_held, 5000

    reader =
      Task.Supervisor.async_nolink(supervisor, fn ->
        Repo.put_dynamic_repo(c.runtime)
        Instantflow.WorkflowRuntime.RecordProjection.load(reader_scope, id)
      end)

    observer =
      start_supervised!(
        Supervisor.child_spec({Postgrex, c.owner_config ++ [database: c.database]},
          id: :nested_read_observer
        )
      )

    try do
      assert wait_for_waiters(observer, c.database, 1, 1000)
    after
      send(writer.pid, :continue_write)
    end

    assert {:ok, {:ok, _}} = Task.await(writer)
    assert {:ok, projection} = Task.await(reader)
    assert projection.data.ticket.revision == 2

    assert Enum.find(projection.data.sections, &(&1.key == "request")).values["summary"] ==
             "Read then written in one transaction"
  end

  @tag :read_lock
  test "a non-key user deactivation waits for a read and fences the next read", c do
    {reader, tag} = held_read(c, c.a_scope, &Tenant.context_scope!(&1).user.active)
    assert_receive {:read_held, ^tag, _}, 5000

    connection =
      start_supervised!(
        Supervisor.child_spec({Postgrex, c.owner_config ++ [database: c.database]},
          id: :deactivation_writer
        )
      )

    observer =
      start_supervised!(
        Supervisor.child_spec({Postgrex, c.owner_config ++ [database: c.database]},
          id: :deactivation_observer
        )
      )

    [[backend]] = Postgrex.query!(connection, "SELECT pg_backend_pid()").rows
    supervisor = start_supervised!(Task.Supervisor)

    writer =
      Task.Supervisor.async_nolink(supervisor, fn ->
        Postgrex.query!(connection, "UPDATE users SET active=false WHERE id=$1", [
          c.a_scope.user_id
        ])
      end)

    try do
      assert wait_for_blocked_backend(observer, backend, 1000)
    after
      send(reader.pid, :release_read)
    end

    assert Task.await(reader) == true
    assert Task.await(writer).num_rows == 1

    assert Tenant.read(c.a_scope, fn _ -> flunk("inactive user authorized") end, :denied) ==
             :denied

    assert Tenant.read(c.b_scope, fn _ -> flunk("inactive user authorized") end, :denied) ==
             :denied
  end

  defp overlapping_reads(c, scopes, read) do
    readers = Enum.map(scopes, &held_read(c, &1, read))

    try do
      backends =
        Enum.map(readers, fn {_task, tag} ->
          assert_receive {:read_held, ^tag, backend}, 5000
          backend
        end)

      assert length(Enum.uniq(backends)) == length(scopes)
    after
      Enum.each(readers, fn {task, _} -> send(task.pid, :release_read) end)
    end

    Enum.map(readers, fn {task, _} -> Task.await(task) end)
  end

  defp held_read(c, scope, read) do
    parent = self()
    tag = make_ref()
    supervisor = start_supervised!(Supervisor.child_spec(Task.Supervisor, id: make_ref()))

    task =
      Task.Supervisor.async_nolink(supervisor, fn ->
        Repo.put_dynamic_repo(c.runtime)

        Tenant.read_context(scope, fn context ->
          value = read.(context)
          [[backend]] = Repo.query!("SELECT pg_backend_pid()").rows
          send(parent, {:read_held, tag, backend})

          receive do
            :release_read -> value
          after
            15_000 -> Repo.rollback(:barrier_timeout)
          end
        end)
      end)

    {task, tag}
  end

  defp wait_for_blocked_backend(_, _, 0), do: false

  defp wait_for_blocked_backend(connection, backend, remaining) do
    [[blocked]] =
      Postgrex.query!(connection, "SELECT cardinality(pg_blocking_pids($1)) > 0", [backend]).rows

    blocked or wait_for_blocked_backend(connection, backend, remaining - 1)
  end

  test "due-work control functions expose only bounded organization IDs to the runtime role", c do
    assert Repo.query!("SELECT current_user").rows == [["instantflow_runtime"]]

    assert Repo.query!("SELECT id FROM public.delivery_organizations($1, 1)", [c.a.id - 1]).rows ==
             [[c.a.id]]

    assert Repo.all(Instantflow.Delivery.Message) == []

    for function <- ["delivery_organizations", "maintenance_organizations"] do
      assert [[true, ["search_path=pg_catalog"], "TABLE(id bigint)", false]] =
               Repo.query!(
                 """
                 SELECT prosecdef, proconfig, pg_get_function_result(p.oid),
                   EXISTS(SELECT FROM aclexplode(p.proacl) a WHERE a.grantee=0 AND a.privilege_type='EXECUTE')
                 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
                 WHERE n.nspname='public' AND p.proname=$1
                 """,
                 [function]
               ).rows
    end

    OperatorRepo.update!(Ecto.Changeset.change(c.a, status: "suspended"))

    ids =
      Repo.query!("SELECT id FROM public.delivery_organizations(0, 100)").rows |> List.flatten()

    refute c.a.id in ids
    refute c.b.id in ids

    assert OperatorRepo.get_by!(Instantflow.Delivery.Message, ticket_id: c.ticket_id).status ==
             "pending"
  end

  test "two independent dispatchers commit each batch attempt and notify recipients once", c do
    {:ok, second} =
      WorkflowRuntime.command(c.a_scope, %{
        "operation" => "create",
        "key" => "second-dispatch-record",
        "workflow_id" => c.version.workflow_id
      })

    ids = [c.ticket_id, second["ticket_id"]]
    Phoenix.PubSub.subscribe(Instantflow.PubSub, WorkflowRuntime.list_topic(c.a_scope))

    connection =
      start_supervised!(
        Supervisor.child_spec(
          {Postgrex, c.owner_config ++ [database: c.database]},
          id: :delivery_gate
        )
      )

    Postgrex.query!(connection, "BEGIN")
    Postgrex.query!(connection, "SELECT id FROM tickets WHERE id=$1 FOR UPDATE", [c.ticket_id])
    supervisor = start_supervised!(Task.Supervisor)
    Application.put_env(:instantflow, :delivery_organizations_per_pass, 1)
    on_exit(fn -> Application.delete_env(:instantflow, :delivery_organizations_per_pass) end)

    tasks =
      for _ <- 1..2 do
        Task.Supervisor.async_nolink(supervisor, fn ->
          Repo.put_dynamic_repo(c.runtime)
          Delivery.drain_page(c.a.id - 1)
        end)
      end

    assert wait_for_waiters(connection, c.database, 2, 1000)
    Postgrex.query!(connection, "COMMIT")
    results = Enum.map(tasks, &Task.await/1)
    assert Enum.sort(for %{results: [{_, {:ok, count}}]} <- results, do: count) == [0, 2]
    assert_receive :requests_changed
    refute_receive :requests_changed

    for id <- ids do
      message = OperatorRepo.get_by!(Instantflow.Delivery.Message, ticket_id: id)
      assert message.attempts == 1
      assert OperatorRepo.get!(Instantflow.WorkflowRuntime.Ticket, id).refreshed_revision == 1

      assert OperatorRepo.aggregate(
               from(a in Instantflow.Delivery.Attempt, where: a.outbox_message_id == ^message.id),
               :count
             ) == 1
    end
  end

  test "batch invalidation cannot publish another tenant's record", c do
    Phoenix.PubSub.subscribe(Instantflow.PubSub, WorkflowRuntime.list_topic(c.a_scope))
    Phoenix.PubSub.subscribe(Instantflow.PubSub, WorkflowRuntime.list_topic(c.b_scope))

    assert {:ok, _} =
             Tenant.raw(c.b.id, fn ->
               Tenant.authorization_gate!(c.b.id)
               WorkflowRuntime.invalidate_lists(c.b.id, [c.ticket_id])
             end)

    refute_receive :requests_changed

    assert {:ok, _} =
             Tenant.raw(c.a.id, fn ->
               Tenant.authorization_gate!(c.a.id)
               WorkflowRuntime.invalidate_lists(c.a.id, [c.ticket_id])
             end)

    assert_receive :requests_changed
    refute_receive :requests_changed
  end

  test "direct delivery and a batch racing on one refresh commit one attempt", c do
    connection =
      start_supervised!(
        Supervisor.child_spec(
          {Postgrex, c.owner_config ++ [database: c.database]},
          id: :direct_delivery_gate
        )
      )

    org = c.a.id
    id = c.ticket_id
    message = OperatorRepo.get_by!(Instantflow.Delivery.Message, ticket_id: id)
    Phoenix.PubSub.subscribe(Instantflow.PubSub, Delivery.topic(org, id))
    Postgrex.query!(connection, "BEGIN")
    Postgrex.query!(connection, "SELECT id FROM tickets WHERE id=$1 FOR UPDATE", [id])
    supervisor = start_supervised!(Task.Supervisor)
    Application.put_env(:instantflow, :delivery_organizations_per_pass, 1)
    on_exit(fn -> Application.delete_env(:instantflow, :delivery_organizations_per_pass) end)

    tasks =
      for operation <- [
            fn -> Delivery.process(org, message.id) end,
            fn -> Delivery.drain_page(org - 1) end
          ] do
        Task.Supervisor.async_nolink(supervisor, fn ->
          Repo.put_dynamic_repo(c.runtime)
          operation.()
        end)
      end

    assert wait_for_waiters(connection, c.database, 2, 1000)
    Postgrex.query!(connection, "COMMIT")

    processed =
      Enum.map(tasks, fn task ->
        case Task.await(task) do
          {:ok, :already_processed} -> 0
          {:ok, %Instantflow.Delivery.Message{status: "succeeded"}} -> 1
          %{results: [{^org, {:ok, count}}]} -> count
        end
      end)

    assert Enum.sum(processed) == 1
    assert_receive {:ticket_changed, ^org, ^id}
    refute_receive {:ticket_changed, ^org, ^id}
    assert OperatorRepo.get!(Instantflow.Delivery.Message, message.id).attempts == 1

    assert OperatorRepo.aggregate(
             from(a in Instantflow.Delivery.Attempt,
               where: a.outbox_message_id == ^message.id
             ),
             :count
           ) == 1

    assert OperatorRepo.get!(Instantflow.WorkflowRuntime.Ticket, id).refreshed_revision == 1
  end

  @tag capture_log: true
  test "one failed tenant rolls back without blocking the next tenant's delivery", c do
    workflow =
      OperatorRepo.insert!(%Instantflow.WorkflowCatalog.Workflow{
        organization_id: c.b.id,
        key: "other",
        name: "Other"
      })

    OperatorRepo.insert!(%Instantflow.WorkflowCatalog.Version{
      organization_id: c.b.id,
      workflow_id: workflow.id,
      number: 1,
      definition: c.version.definition,
      bindings:
        put_in(c.version.bindings, ["departments", "review_department"], c.b_scope.department_id),
      published_by_id: c.a_scope.user_id
    })

    {:ok, result} =
      WorkflowRuntime.command(c.b_scope, %{
        "operation" => "create",
        "key" => "other",
        "workflow_id" => workflow.id
      })

    connection =
      start_supervised!(
        Supervisor.child_spec({Postgrex, c.owner_config ++ [database: c.database]},
          id: :delivery_failure
        )
      )

    Postgrex.query!(connection, """
    CREATE FUNCTION pg_temp.reject_one_delivery() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN IF NEW.organization_id = #{c.a.id} THEN RAISE EXCEPTION 'synthetic failure'; END IF; RETURN NEW; END; $$
    """)

    Postgrex.query!(
      connection,
      "CREATE TRIGGER reject_one_delivery BEFORE UPDATE ON outbox_messages FOR EACH ROW EXECUTE FUNCTION pg_temp.reject_one_delivery()"
    )

    try do
      page = Delivery.drain_page(c.a.id - 1)
      assert {c.a.id, {:error, :dispatch_failed}} in page.results
      assert {c.b.id, {:ok, 1}} in page.results

      assert OperatorRepo.get_by!(Instantflow.Delivery.Message, ticket_id: c.ticket_id).status ==
               "pending"

      assert OperatorRepo.get_by!(Instantflow.Delivery.Message, ticket_id: result["ticket_id"]).status ==
               "succeeded"
    after
      Postgrex.query!(connection, "DROP TRIGGER reject_one_delivery ON outbox_messages")
    end

    assert {c.a.id, {:ok, 1}} in Delivery.drain_page(c.a.id - 1).results
  end

  test "retention skips a locked file and later resumes it on an independent connection", c do
    records =
      for n <- 1..2 do
        OperatorRepo.insert!(%Instantflow.Enrollment.Document{
          organization_id: c.a.id,
          ticket_id: c.ticket_id,
          section_key: "request",
          field_key: "proof",
          object_key: Ecto.UUID.generate(),
          filename: "synthetic-#{n}.pdf",
          media_type: "application/pdf",
          content: "synthetic",
          size: 9,
          sha256: :crypto.hash(:sha256, "synthetic"),
          status: "quarantined",
          uploaded_by_id: c.a_scope.user_id,
          expires_at: DateTime.add(DateTime.utc_now(:second), -60)
        })
      end

    connection =
      start_supervised!(
        Supervisor.child_spec({Postgrex, c.owner_config ++ [database: c.database]},
          id: :retention_gate
        )
      )

    Postgrex.query!(connection, "BEGIN")

    Postgrex.query!(connection, "SELECT id FROM private_documents WHERE id=$1 FOR UPDATE", [
      hd(records).id
    ])

    assert {:ok, {1, nil}} = Instantflow.PrivateDocuments.purge_expired(c.a.id, 1)
    Postgrex.query!(connection, "COMMIT")
    assert {:ok, {1, nil}} = Instantflow.PrivateDocuments.purge_expired(c.a.id, 1)

    assert Enum.all?(
             records,
             &(OperatorRepo.get!(Instantflow.Enrollment.Document, &1.id).content == <<>>)
           )
  end

  test "a real non-owner login denies absent/wrong RLS context and cross-tenant raw SQL", c do
    connection =
      start_supervised!(
        Supervisor.child_spec(
          {Postgrex,
           Keyword.drop(c.owner_config, [:username, :password]) ++
             [
               database: c.database,
               username: "instantflow_runtime",
               password: System.get_env("RUNTIME_DB_PASSWORD", "instantflow-runtime-local-only")
             ]},
          id: :raw_runtime
        )
      )

    assert Postgrex.query!(
             connection,
             "SELECT current_user, rolsuper, rolbypassrls, (SELECT tableowner=current_user FROM pg_tables WHERE tablename='tickets' AND schemaname='public') FROM pg_roles WHERE rolname=current_user"
           ).rows == [["instantflow_runtime", false, false, false]]

    assert Postgrex.query!(connection, "SELECT count(*) FROM tickets").rows == [[0]]
    Postgrex.query!(connection, "BEGIN")

    Postgrex.query!(connection, "SELECT set_config('instantflow.organization_id',$1,true)", [
      to_string(c.b.id)
    ])

    assert Postgrex.query!(connection, "SELECT count(*) FROM tickets WHERE id=$1", [c.ticket_id]).rows ==
             [[0]]

    assert {:error, %Postgrex.Error{postgres: %{code: :foreign_key_violation}}} =
             Postgrex.query(
               connection,
               "INSERT INTO ticket_sections(organization_id,ticket_id,key,values,revision,inserted_at,updated_at) VALUES($1,$2,'forged','{}',1,now(),now())",
               [c.b.id, c.ticket_id]
             )

    Postgrex.query!(connection, "ROLLBACK")
    Postgrex.query!(connection, "BEGIN")

    Postgrex.query!(connection, "SELECT set_config('instantflow.organization_id',$1,true)", [
      to_string(c.a.id)
    ])

    assert Postgrex.query!(connection, "SELECT count(*) FROM tickets WHERE id=$1", [c.ticket_id]).rows ==
             [[1]]

    Postgrex.query!(connection, "COMMIT")
    assert Postgrex.query!(connection, "SELECT count(*) FROM tickets").rows == [[0]]

    assert Postgrex.query!(
             connection,
             "SELECT NULLIF(current_setting('instantflow.organization_id',true),'')"
           ).rows == [[nil]]

    assert {:ok, [id]} =
             Tenant.transaction(c.a_scope, fn _ ->
               Repo.all(from t in Instantflow.WorkflowRuntime.Ticket, select: t.id)
             end)

    assert id == c.ticket_id
    assert Repo.all(Instantflow.WorkflowRuntime.Ticket) == []

    assert {:error, :injected} =
             Tenant.transaction(c.a_scope, fn _ -> Repo.rollback(:injected) end)

    assert Repo.all(Instantflow.WorkflowRuntime.Ticket) == []
  end

  test "suspension serializes against independent command and result-application connections",
       c do
    connection =
      start_supervised!(
        Supervisor.child_spec({Postgrex, c.owner_config ++ [database: c.database]},
          id: :suspension
        )
      )

    message = OperatorRepo.get_by!(Instantflow.Delivery.Message, ticket_id: c.ticket_id)
    Postgrex.query!(connection, "BEGIN")

    Postgrex.query!(connection, "UPDATE organizations SET status='suspended' WHERE id=$1", [
      c.a.id
    ])

    supervisor = start_supervised!(Task.Supervisor)

    command =
      Task.Supervisor.async_nolink(supervisor, fn ->
        Repo.put_dynamic_repo(c.runtime)

        WorkflowRuntime.command(c.a_scope, %{
          "operation" => "create",
          "key" => "blocked-command",
          "workflow_id" => c.version.workflow_id
        })
      end)

    delivery =
      Task.Supervisor.async_nolink(supervisor, fn ->
        Repo.put_dynamic_repo(c.runtime)
        Delivery.process(c.a.id, message.id)
      end)

    assert wait_for_waiters(connection, c.database, 2, 1000)
    Postgrex.query!(connection, "COMMIT")
    assert {:error, :unavailable} = Task.await(command)
    assert {:error, :unavailable} = Task.await(delivery)
    assert OperatorRepo.get!(Instantflow.Delivery.Message, message.id).status == "pending"
    assert Identity.scope(c.a_scope.user_id, c.a.id) == nil
    assert Identity.scope(c.a_scope.user_id, c.b.id)
  end

  test "operator bootstrap is atomic/idempotent and lifecycle changes are audited", c do
    slug = "provision-#{System.unique_integer([:positive])}"

    assert {:error, :invalid_invitation} =
             Instantflow.Organizations.Operator.provision(
               "test operator",
               slug,
               "Escola",
               "invalid",
               "bootstrap"
             )

    assert OperatorRepo.get_by(Organization, slug: slug) == nil

    assert {:ok, %{organization: organization, token: token}} =
             Instantflow.Organizations.Operator.provision(
               "test operator",
               slug,
               "Escola",
               "owner@new.example",
               "bootstrap"
             )

    assert is_binary(token)

    refute OperatorRepo.exists?(
             from r in Instantflow.Access.Role, where: r.organization_id == ^organization.id
           )

    assert {:error, :idempotency_mismatch} =
             Instantflow.Organizations.Operator.provision(
               "test operator",
               slug,
               "Escola",
               "owner@new.example",
               "bootstrap",
               "school"
             )

    assert {:ok, %{organization: school}} =
             Instantflow.Organizations.Operator.provision(
               "test operator",
               slug <> "-school",
               "Escola",
               "owner@school.example",
               "school-kit",
               "school"
             )

    assert %{name: "Professor", permissions: []} =
             OperatorRepo.get_by!(Instantflow.Access.Role,
               organization_id: school.id,
               key: "teacher"
             )

    assert {:error, :idempotency_mismatch} =
             Instantflow.Organizations.Operator.provision(
               "test operator",
               slug <> "-other",
               "Escola",
               "owner@new.example",
               "bootstrap"
             )

    assert OperatorRepo.get_by(Organization, slug: slug <> "-other") == nil

    assert {:ok, %{token: nil}} =
             Instantflow.Organizations.Operator.provision(
               "test operator",
               slug,
               "Escola",
               "owner@new.example",
               "bootstrap"
             )

    assert {:error, :idempotency_mismatch} =
             Instantflow.Organizations.Operator.provision(
               "test operator",
               slug,
               "Changed",
               "owner@new.example",
               "bootstrap"
             )

    assert {:ok, _} =
             Instantflow.Organizations.Operator.set_status(
               "test operator",
               slug,
               "suspended",
               "suspend"
             )

    assert {:ok, _} =
             Instantflow.Organizations.Operator.set_status(
               "test operator",
               slug,
               "active",
               "resume"
             )

    assert OperatorRepo.aggregate(
             from(e in Instantflow.Organizations.Event,
               where: e.organization_id == ^organization.id
             ),
             :count
           ) == 3

    assert Repo.query!("SELECT count(*) FROM organization_events").rows == [[0]]
    assert c.runtime
  end

  test "per-organization scheduling is bounded and queue exhaustion rolls back business rows",
       c do
    original_batch = Application.get_env(:instantflow, :delivery_batch_per_organization)
    original_limit = Application.get_env(:instantflow, :max_pending_deliveries_per_organization)

    on_exit(fn ->
      if original_batch,
        do: Application.put_env(:instantflow, :delivery_batch_per_organization, original_batch),
        else: Application.delete_env(:instantflow, :delivery_batch_per_organization)

      if original_limit,
        do:
          Application.put_env(
            :instantflow,
            :max_pending_deliveries_per_organization,
            original_limit
          ),
        else: Application.delete_env(:instantflow, :max_pending_deliveries_per_organization)
    end)

    Application.put_env(:instantflow, :max_pending_deliveries_per_organization, 0)

    assert {:error, :queue_full} =
             WorkflowRuntime.command(c.a_scope, %{
               "operation" => "create",
               "key" => "over-quota",
               "workflow_id" => c.version.workflow_id
             })

    assert length(WorkflowRuntime.search(c.a_scope).tickets) == 1
    Application.put_env(:instantflow, :max_pending_deliveries_per_organization, 1000)

    for number <- 1..3,
        do:
          assert(
            {:ok, _} =
              WorkflowRuntime.command(c.a_scope, %{
                "operation" => "create",
                "key" => "backlog-#{number}",
                "workflow_id" => c.version.workflow_id
              })
          )

    workflow =
      OperatorRepo.insert!(%Instantflow.WorkflowCatalog.Workflow{
        organization_id: c.b.id,
        key: "simple_approval",
        name: "Cópia B"
      })

    OperatorRepo.insert!(%Instantflow.WorkflowCatalog.Version{
      organization_id: c.b.id,
      workflow_id: workflow.id,
      number: 1,
      definition: c.version.definition,
      bindings:
        put_in(c.version.bindings, ["departments", "review_department"], c.b_scope.department_id),
      published_by_id: c.a_scope.user_id
    })

    {:ok, result} =
      WorkflowRuntime.command(c.b_scope, %{
        "operation" => "create",
        "key" => "b-work",
        "workflow_id" => workflow.id
      })

    Application.put_env(:instantflow, :delivery_batch_per_organization, 1)
    Delivery.drain()
    assert length(Delivery.pending_ids(c.a.id)) == 1

    assert OperatorRepo.get_by!(Instantflow.Delivery.Message, ticket_id: result["ticket_id"]).status ==
             "succeeded"

    assert OperatorRepo.aggregate(
             from(m in Instantflow.Delivery.Message,
               where: m.organization_id == ^c.a.id and m.status == "succeeded"
             ),
             :count
           ) == 1
  end

  test "lost bootstrap invitations can be recovered without replay or password takeover" do
    slug = "recovery-#{System.unique_integer([:positive])}"

    {:ok, original} =
      Instantflow.Organizations.Operator.provision(
        "operator",
        slug,
        "Recovery School",
        "recover@example.com",
        "provision"
      )

    {:ok, replacement} =
      Instantflow.Organizations.Operator.reissue_bootstrap(
        "operator",
        slug,
        "recover@example.com",
        "recover"
      )

    assert {:ok, %{token: nil}} =
             Instantflow.Organizations.Operator.reissue_bootstrap(
               "operator",
               slug,
               "recover@example.com",
               "recover"
             )

    assert {:error, :idempotency_mismatch} =
             Instantflow.Organizations.Operator.reissue_bootstrap(
               "operator",
               slug,
               "other@example.com",
               "recover"
             )

    assert {:error, :invalid_invitation} = Identity.accept_invitation(original.token, %{})

    assert {:ok, _} =
             Identity.accept_invitation(replacement.token, %{
               "name" => "Pessoa Recuperada",
               "password" => "fictional-password-123"
             })

    assert {:error, :already_bootstrapped} =
             Instantflow.Organizations.Operator.reissue_bootstrap(
               "operator",
               slug,
               "other@example.com",
               "later"
             )
  end

  test "overlapping same-section saves have one winner and one conflict", c do
    {:ok, data} = WorkflowRuntime.get(c.a_scope, c.ticket_id)

    first =
      Instantflow.CollaborationFixtures.section_command(data, "request", %{"summary" => "A"})

    second = %{first | "key" => "competing", "values" => %{"summary" => "B"}}
    results = race(c, c.ticket_id, [first, second])
    assert Enum.count(results, &match?({:ok, _}, &1)) == 1
    assert {:error, :conflict} in results
    {:ok, final} = WorkflowRuntime.get(c.a_scope, c.ticket_id)
    assert final.ticket.revision == 2
    assert hd(final.sections).revision == 2
    assert length(final.events) == 2
    assert count_receipts(c.ticket_id) == 2
  end

  test "local grants enforce RLS and composite ownership under the non-owner login", c do
    {:ok, {_, _}} =
      Instantflow.Access.grant(c.a_scope, c.a_scope.id, c.a_scope.department_id, "finance")

    connection =
      start_supervised!(
        Supervisor.child_spec(
          {Postgrex,
           Keyword.drop(c.owner_config, [:username, :password]) ++
             [
               database: c.database,
               username: "instantflow_runtime",
               password: System.get_env("RUNTIME_DB_PASSWORD", "instantflow-runtime-local-only")
             ]},
          id: :grant_rls
        )
      )

    assert Postgrex.query!(connection, "SELECT count(*) FROM membership_grants").rows == [[0]]
    Postgrex.query!(connection, "BEGIN")

    Postgrex.query!(connection, "SELECT set_config('instantflow.organization_id',$1,true)", [
      to_string(c.b.id)
    ])

    assert Postgrex.query!(connection, "SELECT count(*) FROM membership_grants").rows == [[0]]

    assert {:error, %Postgrex.Error{postgres: %{code: :foreign_key_violation}}} =
             Postgrex.query(
               connection,
               "INSERT INTO membership_grants(organization_id,membership_id,department_id,role,inserted_at,updated_at) VALUES($1,$2,$3,'finance',now(),now())",
               [c.b.id, c.a_scope.id, c.b_scope.department_id]
             )

    Postgrex.query!(connection, "ROLLBACK")
  end

  test "independent sections both commit through overlapping connections", c do
    {id, data} = collaborative_ticket(c)

    commands =
      for key <- ["request", "notes"],
          do: Instantflow.CollaborationFixtures.section_command(data, key, %{"summary" => key})

    [first, second] = commands
    peer = reviewer(c, "sections")
    assert Enum.all?(race(c, id, [first, {peer, second}]), &match?({:ok, _}, &1))
    {:ok, final} = WorkflowRuntime.get(c.a_scope, id)
    assert final.ticket.revision == 3
    assert Enum.all?(final.sections, &(&1.revision == 2))
    assert length(final.events) == 3
    assert count_receipts(id) == 3
  end

  test "overlapping case creation retries resolve only the original actor and payload", c do
    command = %{
      "operation" => "create",
      "key" => Ecto.UUID.generate(),
      "workflow_id" => c.version.workflow_id,
      "expected_version_id" => c.version.id
    }

    assert :unknown = WorkflowRuntime.creation_receipt(c.a_scope, command)
    [first, second] = race(c, {:workflow, c.version.workflow_id}, [command, command])
    assert {:ok, %{"ticket_id" => id}} = first
    assert second == first
    assert count_receipts(id) == 1
    assert {:ok, %{events: [%{operation: "create"}]}} = WorkflowRuntime.get(c.a_scope, id)
    assert {:ok, ^id} = WorkflowRuntime.creation_receipt(c.a_scope, command)
    assert :unknown = WorkflowRuntime.creation_receipt(c.b_scope, command)
    assert :unknown = WorkflowRuntime.creation_receipt(reviewer(c, "receipt"), command)

    assert :unknown =
             WorkflowRuntime.creation_receipt(
               c.a_scope,
               Map.delete(command, "expected_version_id")
             )

    assert {:error, :idempotency_mismatch} =
             WorkflowRuntime.command(c.a_scope, Map.delete(command, "expected_version_id"))

    assert {:ok, %{"ticket_id" => another}} =
             WorkflowRuntime.command(c.a_scope, %{command | "key" => Ecto.UUID.generate()})

    refute id == another
  end

  test "overlapping duplicate delivery of the same command creates one effect and receipt", c do
    {:ok, data} = WorkflowRuntime.get(c.a_scope, c.ticket_id)

    command =
      Instantflow.CollaborationFixtures.section_command(data, "request", %{"summary" => "Uma vez"})

    [first, second] = race(c, c.ticket_id, [command, command])
    assert {:ok, _} = first
    assert first == second
    {:ok, final} = WorkflowRuntime.get(c.a_scope, c.ticket_id)
    assert final.ticket.revision == 2
    assert length(final.events) == 2
    assert count_receipts(c.ticket_id) == 2

    assert OperatorRepo.aggregate(
             from(m in Instantflow.Delivery.Message, where: m.ticket_id == ^c.ticket_id),
             :count
           ) == 2
  end

  test "competing transitions commit once and saving reviewed content invalidates a transition",
       c do
    {id, _} = collaborative_ticket(c)

    {:ok, _} =
      Instantflow.WorkflowFixtures.save(c.a_scope, id, Instantflow.WorkflowFixtures.values())

    command = Instantflow.WorkflowFixtures.transition_command(c.a_scope, id, "submit")
    results = race(c, id, [command, %{command | "key" => "second-transition"}])
    assert Enum.count(results, &match?({:ok, _}, &1)) == 1
    {:ok, final} = WorkflowRuntime.get(c.a_scope, id)
    assert final.ticket.stage == "review"
    assert length(final.events) == 3

    first_reviewer = reviewer(c, "approval-a")
    second_reviewer = reviewer(c, "approval-b")
    approval = Instantflow.WorkflowFixtures.transition_command(first_reviewer, id, "approve")

    approvals =
      race(c, id, [
        {first_reviewer, approval},
        {second_reviewer, %{approval | "key" => "competing-approval"}}
      ])

    assert Enum.count(approvals, &match?({:ok, _}, &1)) == 1
    {:ok, approved} = WorkflowRuntime.get(first_reviewer, id)
    assert Enum.count(approved.events, &(&1.operation == "approve")) == 1
    assert count_receipts(id) == 4

    {other_id, _} = collaborative_ticket(c, 2)

    {:ok, _} =
      Instantflow.WorkflowFixtures.save(
        c.a_scope,
        other_id,
        Instantflow.WorkflowFixtures.values()
      )

    {:ok, data} = WorkflowRuntime.get(c.a_scope, other_id)

    save =
      Instantflow.CollaborationFixtures.section_command(data, "notes", %{
        "summary" => "Novo conteúdo"
      })

    submit = Instantflow.WorkflowFixtures.transition_command(c.a_scope, other_id, "submit")
    results = race(c, other_id, [{reviewer(c, "reviewed"), save}, submit])
    assert Enum.count(results, &match?({:ok, _}, &1)) == 1
    assert {:error, :conflict} in results
    assert count_receipts(other_id) == 3
  end

  test "membership revocation holds the exclusive authorization gate until commit", c do
    parent = self()
    supervisor = start_supervised!(Task.Supervisor)

    # Use a distinct administrator so the target is not self-revoked.
    admin_user =
      OperatorRepo.insert!(
        User.changeset(%User{email: "gate#{c.a.id}@example.com"}, %{
          name: "Admin",
          password: "fictional-password-123"
        })
      )

    OperatorRepo.insert!(%Membership{
      organization_id: c.a.id,
      user_id: admin_user.id,
      department_id: c.a_scope.department_id,
      role: "admin"
    })

    admin = Identity.scope(admin_user.id, c.a.id)

    revoker =
      Task.Supervisor.async_nolink(supervisor, fn ->
        Repo.put_dynamic_repo(c.runtime)

        Repo.transaction(fn ->
          result = Identity.revoke(admin, c.a_scope.id)
          send(parent, :revocation_holds_gate)

          receive do
            :commit -> result
          after
            5000 -> Repo.rollback(:barrier_timeout)
          end
        end)
      end)

    assert_receive :revocation_holds_gate, 5000

    command =
      Task.Supervisor.async_nolink(supervisor, fn ->
        Repo.put_dynamic_repo(c.runtime)

        WorkflowRuntime.command(c.a_scope, %{
          "operation" => "create",
          "key" => "revoked",
          "workflow_id" => c.version.workflow_id
        })
      end)

    connection =
      start_supervised!(
        Supervisor.child_spec({Postgrex, c.owner_config ++ [database: c.database]},
          id: :gate_observer
        )
      )

    assert wait_for_waiters(connection, c.database, 1, 1000)
    send(revoker.pid, :commit)
    assert {:ok, {:ok, _}} = Task.await(revoker)
    assert {:error, :forbidden} = Task.await(command)
    assert count_receipts(c.ticket_id) == 1
    assert Identity.scope(c.a_scope.user_id, c.a.id) == nil
  end

  test "a grant revoked by an overlapping transaction cannot authorize a queued save", c do
    {id, _} = collaborative_ticket(c)

    {:ok, {_, grant}} =
      Instantflow.Access.grant(c.a_scope, c.a_scope.id, c.a_scope.department_id, "finance")

    {:ok, data} = WorkflowRuntime.get(c.a_scope, id)

    command =
      Instantflow.CollaborationFixtures.section_command(data, "finance", %{
        "summary" => "Revogado"
      })

    parent = self()
    supervisor = start_supervised!(Task.Supervisor)

    revoker =
      Task.Supervisor.async_nolink(supervisor, fn ->
        Repo.put_dynamic_repo(c.runtime)

        Repo.transaction(fn ->
          result = Instantflow.Access.revoke(c.a_scope, grant.id)
          send(parent, :grant_revocation_holds_gate)

          receive do
            :commit -> result
          after
            5000 -> Repo.rollback(:barrier_timeout)
          end
        end)
      end)

    assert_receive :grant_revocation_holds_gate, 5000

    writer =
      Task.Supervisor.async_nolink(supervisor, fn ->
        Repo.put_dynamic_repo(c.runtime)
        WorkflowRuntime.command(c.a_scope, command)
      end)

    connection =
      start_supervised!(
        Supervisor.child_spec({Postgrex, c.owner_config ++ [database: c.database]},
          id: :grant_gate_observer
        )
      )

    assert wait_for_waiters(connection, c.database, 1, 1000)
    send(revoker.pid, :commit)
    assert {:ok, {:ok, _}} = Task.await(revoker)
    assert {:error, :forbidden} = Task.await(writer)
    assert count_receipts(id) == 1

    assert OperatorRepo.get_by!(Instantflow.WorkflowRuntime.Section,
             ticket_id: id,
             key: "finance"
           ).values == %{}

    assert OperatorRepo.aggregate(
             from(e in Instantflow.WorkflowRuntime.Event, where: e.ticket_id == ^id),
             :count
           ) == 1
  end

  test "queued composite projection observes a committed grant revocation", c do
    alias Instantflow.WorkflowRuntime.RecordProjection
    {id, _} = collaborative_ticket(c)

    {:ok, {_, grant}} =
      Instantflow.Access.grant(c.a_scope, c.a_scope.id, c.a_scope.department_id, "finance")

    {:ok, before} = RecordProjection.load(c.a_scope, id)
    assert "finance" in before.data.editable

    parent = self()
    supervisor = start_supervised!(Task.Supervisor)

    revoker =
      Task.Supervisor.async_nolink(supervisor, fn ->
        Repo.put_dynamic_repo(c.runtime)

        Repo.transaction(fn ->
          result = Instantflow.Access.revoke(c.a_scope, grant.id)
          send(parent, :projection_revocation_holds_gate)

          receive do
            :commit -> result
          after
            5000 -> Repo.rollback(:barrier_timeout)
          end
        end)
      end)

    assert_receive :projection_revocation_holds_gate, 5000

    reader =
      Task.Supervisor.async_nolink(supervisor, fn ->
        Repo.put_dynamic_repo(c.runtime)
        RecordProjection.load(c.a_scope, id)
      end)

    connection =
      start_supervised!(
        Supervisor.child_spec(
          {Postgrex, c.owner_config ++ [database: c.database]},
          id: :projection_gate_observer
        )
      )

    assert wait_for_waiters(connection, c.database, 1, 1000)
    send(revoker.pid, :commit)
    assert {:ok, {:ok, _}} = Task.await(revoker)
    assert {:ok, projection} = Task.await(reader)
    refute "finance" in projection.data.editable
    refute Enum.any?(projection.data.sections, &(&1.key == "finance"))

    assert Repo.query!("SELECT NULLIF(current_setting('instantflow.organization_id', true), '')").rows ==
             [[nil]]
  end

  test "overlapping draft saves and publication use real non-owner connections and compare revisions",
       c do
    alias Instantflow.WorkflowCatalog.{Draft, Templates, TemplateEvent}
    {:ok, draft} = Templates.clone(c.a_scope, c.version.id)

    connection =
      start_supervised!(
        Supervisor.child_spec({Postgrex, c.owner_config ++ [database: c.database]},
          id: :draft_barrier
        )
      )

    Postgrex.query!(connection, "BEGIN")

    Postgrex.query!(connection, "SELECT id FROM workflow_drafts WHERE id=$1 FOR UPDATE", [
      draft.id
    ])

    supervisor = start_supervised!(Task.Supervisor)

    tasks =
      for name <- ["Edição A", "Edição B"] do
        Task.Supervisor.async_nolink(supervisor, fn ->
          Repo.put_dynamic_repo(c.runtime)

          Templates.save(
            c.a_scope,
            draft.id,
            1,
            Map.put(draft.definition, "name", name),
            draft.bindings
          )
        end)
      end

    assert wait_for_waiters(connection, c.database, 2, 1000)
    Postgrex.query!(connection, "COMMIT")
    results = Enum.map(tasks, &Task.await/1)
    assert Enum.count(results, &match?({:ok, %Draft{revision: 2}}, &1)) == 1
    assert Enum.count(results, &(&1 == {:error, :conflict})) == 1
    assert {:ok, %{revision: 2} = saved} = Templates.get(c.a_scope, draft.id)

    assert OperatorRepo.aggregate(
             from(e in TemplateEvent, where: e.draft_id == ^draft.id),
             :count
           ) == 2

    assert {:error, :forbidden} = Templates.get(c.b_scope, draft.id)

    OperatorRepo.update_all(from(m in Membership, where: m.id == ^c.b_scope.id),
      set: [role: "admin"]
    )

    b_admin = Identity.scope(c.b_scope.user_id, c.b_scope.organization_id)
    assert {:error, :not_found} = Templates.get(b_admin, draft.id)
    assert Repo.all(Draft) == []
    assert Repo.all(TemplateEvent) == []

    assert_raise Ecto.ConstraintError, fn ->
      Tenant.transaction(b_admin, fn _ ->
        Repo.insert!(%Draft{
          organization_id: b_admin.organization_id,
          workflow_id: draft.workflow_id,
          base_version_id: draft.base_version_id,
          definition: draft.definition,
          bindings: draft.bindings,
          created_by_id: b_admin.user_id,
          updated_by_id: b_admin.user_id
        })
      end)
    end

    assert {:ok, []} =
             Tenant.transaction(c.b_scope, fn _ ->
               Repo.all(from d in Draft, where: d.id == ^draft.id)
             end)

    Postgrex.query!(connection, "BEGIN")

    Postgrex.query!(connection, "SELECT id FROM workflow_drafts WHERE id=$1 FOR UPDATE", [
      draft.id
    ])

    tasks =
      for _ <- 1..2 do
        Task.Supervisor.async_nolink(supervisor, fn ->
          Repo.put_dynamic_repo(c.runtime)
          Templates.publish(c.a_scope, saved.id, saved.revision)
        end)
      end

    assert wait_for_waiters(connection, c.database, 2, 1000)
    Postgrex.query!(connection, "COMMIT")
    results = Enum.map(tasks, &Task.await/1)

    assert Enum.count(
             results,
             &match?({:ok, %Instantflow.WorkflowCatalog.Version{number: 2}}, &1)
           ) == 1

    assert Enum.count(results, &(&1 == {:error, :already_published})) == 1

    assert OperatorRepo.aggregate(
             from(e in TemplateEvent,
               where: e.draft_id == ^draft.id and e.operation == "published"
             ),
             :count
           ) == 1

    assert OperatorRepo.get!(Instantflow.WorkflowRuntime.Ticket, c.ticket_id).workflow_version_id ==
             c.version.id

    assert_raise Postgrex.Error, fn ->
      Tenant.transaction(c.a_scope, fn _ ->
        Repo.query!("UPDATE workflow_drafts SET revision=revision+1 WHERE id=$1", [draft.id])
      end)
    end

    assert_raise Postgrex.Error, fn ->
      Tenant.transaction(c.a_scope, fn _ ->
        Repo.query!("DELETE FROM template_events WHERE draft_id=$1", [draft.id])
      end)
    end
  end

  test "participant, ticket and private object tables enforce tenant RLS under the real runtime role",
       c do
    f = enrollment_runtime(c)

    {:ok, document} =
      Instantflow.EnrollmentFixtures.upload(
        f.parent,
        f.enrollment.id,
        "documento.pdf",
        Instantflow.EnrollmentFixtures.pdf()
      )

    for table <- [
          Instantflow.WorkflowRuntime.Ticket,
          Instantflow.Participants.Relationship,
          Instantflow.Enrollment.Document
        ] do
      assert Repo.aggregate(table, :count) == 0
      assert {:ok, 0} = Tenant.raw(c.b.id, fn -> Repo.aggregate(table, :count) end)
      assert {:ok, count} = Tenant.raw(c.a.id, fn -> Repo.aggregate(table, :count) end)
      assert count > 0
    end

    assert_raise Ecto.ConstraintError, fn ->
      Tenant.raw(c.b.id, fn ->
        Repo.insert!(%Instantflow.Participants.Relationship{
          organization_id: c.b.id,
          workflow_id: f.version.workflow_id,
          ticket_id: f.enrollment.id,
          relationship: "family",
          membership_id: c.b_scope.id
        })
      end)
    end

    assert {:error, :not_found} =
             Instantflow.PrivateDocuments.download(c.b_scope, document.object_key)
  end

  test "two verified guardians overlap on one section and preserve one winning revision", c do
    f = enrollment_runtime(c)

    other =
      Instantflow.BuilderFixtures.invite_external(
        c.a_scope,
        "second-parent#{c.a.id}@example.test"
      )

    Instantflow.EnrollmentFixtures.link(c.a_scope, other, f.enrollment.id)
    {:ok, data} = WorkflowRuntime.get(c.a_scope, f.enrollment.ticket_id)

    first =
      Instantflow.CollaborationFixtures.section_command(data, "application", %{
        "student_name" => "Primeiro"
      })

    second = %{first | "key" => "other-guardian", "values" => %{"student_name" => "Segundo"}}
    receipts_before = count_receipts(data.ticket.id)
    results = race(c, data.ticket.id, [{f.parent, first}, {other, second}])
    assert Enum.count(results, &match?({:ok, _}, &1)) == 1
    assert {:error, :conflict} in results
    assert {:ok, final} = WorkflowRuntime.get(f.parent, f.enrollment.id)
    assert Enum.find(final.sections, &(&1.key == "application")).revision == 2
    assert count_receipts(data.ticket.id) == receipts_before + 1
  end

  test "guardian-link revocation commits before a queued parent mutation reauthorizes", c do
    f = enrollment_runtime(c)
    observer = self()
    supervisor = start_supervised!(Task.Supervisor)
    receipts_before = count_receipts(f.enrollment.id)

    revoker =
      Task.Supervisor.async_nolink(supervisor, fn ->
        Repo.put_dynamic_repo(c.runtime)

        Repo.transaction(fn ->
          result =
            Instantflow.Participants.command(
              c.a_scope,
              Instantflow.EnrollmentFixtures.relationship_command(
                f.enrollment.id,
                f.parent.id,
                "revoke",
                f.link.revision
              )
            )

          send(observer, :guardian_gate_held)

          receive do
            :commit -> result
          after
            5000 -> Repo.rollback(:barrier_timeout)
          end
        end)
      end)

    assert_receive :guardian_gate_held, 5000

    command =
      Task.Supervisor.async_nolink(supervisor, fn ->
        Repo.put_dynamic_repo(c.runtime)

        WorkflowRuntime.command(f.parent, %{
          "operation" => "save_section",
          "ticket_id" => f.enrollment.id,
          "section" => "application",
          "values" => %{"student_name" => "Não deve salvar"},
          "expected_stage_revision" => 1,
          "expected_section_revision" => 1,
          "key" => "revoked-family"
        })
      end)

    connection =
      start_supervised!(
        Supervisor.child_spec({Postgrex, c.owner_config ++ [database: c.database]},
          id: :guardian_observer
        )
      )

    assert wait_for_waiters(connection, c.database, 1, 1000)
    send(revoker.pid, :commit)
    assert {:ok, {:ok, _}} = Task.await(revoker)
    assert {:error, :forbidden} = Task.await(command)
    assert count_receipts(f.enrollment.ticket_id) == receipts_before + 1
    assert {:error, :not_found} = Instantflow.EnrollmentFixtures.portal(f)
  end

  defp enrollment_runtime(c) do
    departments =
      Map.new(~w(admissions academic finance it), &{&1 <> "_department", c.a_scope.department_id})

    {:ok, version} = Instantflow.EnrollmentFixtures.install(c.a_scope, departments)
    enrollment = Instantflow.EnrollmentFixtures.create_record(c.a_scope, version.workflow_id)

    parent =
      Instantflow.BuilderFixtures.invite_external(c.a_scope, "parent#{c.a.id}@example.test")

    link = Instantflow.EnrollmentFixtures.link(c.a_scope, parent, enrollment.id)
    %{enrollment: enrollment, parent: parent, link: link, version: version}
  end

  defp collaborative_ticket(c, expected_version \\ 1) do
    bindings = %{
      "roles" => %{
        "requester" => ["admin", "staff"],
        "reviewer" => ["staff"],
        "finance" => ["finance"]
      },
      "departments" => %{"review_department" => c.a_scope.department_id}
    }

    {:ok, version} =
      WorkflowCatalog.publish(
        c.a_scope,
        Instantflow.CollaborationFixtures.collaborative_definition(),
        bindings,
        expected_version
      )

    {:ok, result} =
      WorkflowRuntime.command(c.a_scope, %{
        "operation" => "create",
        "key" => Ecto.UUID.generate(),
        "workflow_id" => version.workflow_id
      })

    {:ok, data} = WorkflowRuntime.get(c.a_scope, result["ticket_id"])
    {result["ticket_id"], data}
  end

  defp reviewer(c, suffix) do
    user =
      OperatorRepo.insert!(
        User.changeset(%User{email: "peer#{c.a.id}-#{suffix}@example.com"}, %{
          name: "Revisor",
          password: "fictional-password-123"
        })
      )

    OperatorRepo.insert!(%Membership{
      organization_id: c.a.id,
      user_id: user.id,
      department_id: c.a_scope.department_id,
      role: "staff"
    })

    Identity.scope(user.id, c.a.id)
  end

  test "shared-budget races across templates serialize on one account with independent finance actors",
       c do
    alias Instantflow.{Access, Finance}
    alias Instantflow.Finance.{Account, Entry}
    alias Instantflow.WorkflowFixtures, as: W
    {:ok, _} = Access.grant(c.a_scope, c.a_scope.id, c.a_scope.department_id, "teacher")
    {:ok, _} = Access.grant(c.a_scope, c.a_scope.id, c.a_scope.department_id, "head")
    requester = Identity.scope(c.a_scope.user_id, c.a.id)
    first = reviewer(c, "finance1")
    second = reviewer(c, "finance2")

    for actor <- [first, second], role <- ~w(finance finance_allocator) do
      {:ok, _} = Access.grant(c.a_scope, actor.id, actor.department_id, role)
    end

    {:ok, account} = Finance.create_account(c.a_scope, c.a_scope.department_id, "Orçamento")
    {:ok, _} = Finance.allocate(first, account.id, 10_000, "Dotação", "allocation")

    deps =
      Map.new(~w(head finance operations safety), &{&1 <> "_department", c.a_scope.department_id})

    commands =
      for {template, actor} <- [{"requisition", first}, {"field_trip", second}] do
        {:ok, version} = Finance.install(c.a_scope, template, deps, account.id)
        f = %{requester: requester, head: requester, version: version}
        id = Instantflow.FinanceFixtures.request(f)
        {actor, W.transition_command(actor, id, "reserve")}
      end

    connection =
      start_supervised!(
        Supervisor.child_spec({Postgrex, c.owner_config ++ [database: c.database]},
          id: make_ref()
        )
      )

    Postgrex.query!(connection, "BEGIN")

    Postgrex.query!(connection, "SELECT id FROM budget_accounts WHERE id=$1 FOR UPDATE", [
      account.id
    ])

    supervisor = start_supervised!(Supervisor.child_spec(Task.Supervisor, id: make_ref()))

    tasks =
      for {actor, command} <- commands do
        Task.Supervisor.async_nolink(supervisor, fn ->
          Repo.put_dynamic_repo(c.runtime)
          WorkflowRuntime.command(actor, command)
        end)
      end

    assert wait_for_waiters(connection, c.database, 2, 1000)
    Postgrex.query!(connection, "COMMIT")
    results = Enum.map(tasks, &Task.await/1)
    assert Enum.count(results, &match?({:ok, _}, &1)) == 1
    assert {:error, :insufficient_budget} in results

    assert %Account{reserved: 6000, spent: 0, allocated: 10_000} =
             OperatorRepo.get!(Account, account.id)

    assert OperatorRepo.aggregate(
             from(e in Entry, where: e.account_id == ^account.id and e.operation == "reserve"),
             :count
           ) == 1

    winner =
      Enum.find(commands, fn {_, command} ->
        OperatorRepo.get!(Instantflow.WorkflowRuntime.Ticket, command["ticket_id"]).stage ==
          "purchase"
      end)

    {actor, command} = winner
    before_count = count_receipts(command["ticket_id"])
    assert {:ok, _} = WorkflowRuntime.command(actor, command)
    assert count_receipts(command["ticket_id"]) == before_count
    assert [%{available: 4000}] = Finance.accounts(first)
    assert [%{available: 4000}] = Finance.accounts(second)
  end

  test "shared finance identity cannot bind or charge another tenant account and raw RLS stays closed",
       c do
    alias Instantflow.{Access, Finance}
    alias Instantflow.Finance.{Account, Entry, Hold}
    {:ok, _} = Access.grant(c.a_scope, c.a_scope.id, c.a_scope.department_id, "finance_allocator")
    {:ok, account_a} = Finance.create_account(c.a_scope, c.a_scope.department_id, "Orçamento")
    {:ok, _} = Finance.allocate(c.a_scope, account_a.id, 9000, "Dotação A", "same-key")

    OperatorRepo.get!(Membership, c.b_scope.id)
    |> Ecto.Changeset.change(role: "admin")
    |> OperatorRepo.update!()

    b = Identity.scope(c.b_scope.user_id, c.b.id)
    {:ok, _} = Access.grant(b, b.id, b.department_id, "finance_allocator")
    {:ok, account_b} = Finance.create_account(b, b.department_id, "Orçamento")
    {:ok, _} = Finance.allocate(b, account_b.id, 3000, "Dotação B", "same-key")
    assert [%{allocated: 3000}] = Finance.accounts(b)
    assert [%{allocated: 9000}] = Finance.accounts(c.a_scope)
    assert {:error, :invalid_budget} = Finance.allocate(b, account_a.id, 10, "Forjado", "foreign")
    deps = Map.new(~w(head finance operations safety), &{&1 <> "_department", b.department_id})
    assert {:error, :invalid_bindings} = Finance.install(b, "requisition", deps, account_a.id)
    assert Repo.all(Account) == []
    assert Repo.all(Entry) == []
    assert Repo.all(Hold) == []

    assert {:ok, []} =
             Tenant.transaction(b, fn _ ->
               Repo.all(from e in Entry, where: e.account_id == ^account_a.id)
             end)

    assert {:ok, []} =
             Tenant.transaction(b, fn _ ->
               Repo.all(from a in Account, where: a.id == ^account_a.id)
             end)

    assert Finance.entries(b, account_a.id) == []
    {:ok, _} = Access.grant(c.a_scope, c.a_scope.id, c.a_scope.department_id, "finance")
    {:ok, _} = Access.grant(b, b.id, b.department_id, "finance")

    assert {:error, :invalid_budget} =
             Finance.allocate(b, account_a.id, 10, "Forjado com ambos os perfis", "foreign2")

    assert_raise Postgrex.Error, fn ->
      Tenant.transaction(b, fn _ ->
        Repo.query!(
          "INSERT INTO budget_holds(organization_id,account_id,ticket_id,amount,status) VALUES($1,$2,$3,1,'reserved')",
          [b.organization_id, account_a.id, c.ticket_id]
        )
      end)
    end

    assert_raise Postgrex.Error, fn ->
      Tenant.transaction(c.a_scope, fn _ -> Repo.update_all(Entry, set: [amount: 1]) end)
    end

    assert {:error, :not_found} = WorkflowRuntime.get(b, c.ticket_id)
    assert WorkflowRuntime.search(b).total == 0

    for {admin, scope} <- [{c.a_scope, c.a_scope}, {b, b}], role <- ~w(teacher head) do
      {:ok, _} = Access.grant(admin, scope.id, scope.department_id, role)
    end

    deps_a =
      Map.new(~w(head finance operations safety), &{&1 <> "_department", c.a_scope.department_id})

    {:ok, trip_a} = Finance.install(c.a_scope, "field_trip", deps_a, account_a.id)
    {:ok, trip_b} = Finance.install(b, "field_trip", deps, account_b.id)

    ticket_a =
      Instantflow.FinanceFixtures.request(%{
        requester: c.a_scope,
        head: c.a_scope,
        version: trip_a
      })

    ticket_b =
      Instantflow.FinanceFixtures.request(%{requester: b, head: b, version: trip_b}, 2000)

    assert Instantflow.WorkflowCatalog.Views.search(b, trip_a.workflow_id, "calendar").total == 0

    assert [%{id: ^ticket_b}] =
             Instantflow.WorkflowCatalog.Views.search(b, trip_b.workflow_id, "calendar").rows

    assert WorkflowRuntime.search(b).counts == %{"finance" => 1}
    assert {:error, :not_found} = WorkflowRuntime.get(b, ticket_a)

    assert {:error, :not_found} =
             WorkflowRuntime.command(b, %{
               "operation" => "transition",
               "key" => "foreign-ticket",
               "ticket_id" => ticket_a,
               "transition" => "reserve",
               "expected_revision" => 1,
               "section_revisions" => %{},
               "reason" => nil
             })
  end

  defp incident_runtime(c) do
    for role <- ~w(teacher dean) do
      {:ok, _} = Instantflow.Access.grant(c.a_scope, c.a_scope.id, c.a_scope.department_id, role)
    end

    counselor = reviewer(c, "incident-counselor")

    {:ok, _} =
      Instantflow.Access.grant(c.a_scope, counselor.id, counselor.department_id, "counselor")

    dean = Identity.scope(c.a_scope.user_id, c.a.id)
    counselor = Identity.scope(counselor.user_id, c.a.id)

    {:ok, version} =
      Instantflow.IncidentFixtures.install(c.a_scope, %{
        "dean_department" => dean.department_id,
        "support_department" => dean.department_id
      })

    f = %{teacher: dean, dean: dean, counselor: counselor, version: version}
    id = Instantflow.IncidentFixtures.report(f)
    Instantflow.IncidentFixtures.followup(f, id)
    {f, id}
  end

  defp incident_save(actor, id, key, values) do
    {:ok, data} = WorkflowRuntime.get(actor, id)
    section = Enum.find(data.sections, &(&1.key == key))

    %{
      "operation" => "save_section",
      "key" => Ecto.UUID.generate(),
      "ticket_id" => id,
      "section" => key,
      "values" => values,
      "expected_stage_revision" => data.ticket.stage_revision,
      "expected_section_revision" => section.revision
    }
  end

  test "incident dean and named counselor overlap separate writes; support conflicts are isolated",
       c do
    {f, id} = incident_runtime(c)

    commands = [
      {f.dean,
       incident_save(f.dean, id, "discipline", %{
         "triage" => "Triagem",
         "resolution" => "Resolução"
       })},
      {f.counselor, incident_save(f.counselor, id, "support", %{"notes" => "CONFIDENCIAL"})}
    ]

    assert Enum.all?(race(c, id, commands), &match?({:ok, _}, &1))
    {:ok, data} = WorkflowRuntime.get(f.dean, id)
    refute inspect(data) =~ "CONFIDENCIAL"
    first = incident_save(f.counselor, id, "support", %{"notes" => "Primeiro"})
    second = %{first | "key" => Ecto.UUID.generate(), "values" => %{"notes" => "Segundo"}}
    results = race(c, id, [{f.counselor, first}, {f.counselor, second}])
    assert Enum.count(results, &match?({:ok, _}, &1)) == 1
    assert {:error, :conflict} in results

    member_b =
      OperatorRepo.insert!(%Membership{
        organization_id: c.b.id,
        user_id: f.counselor.user_id,
        department_id: c.b_scope.department_id,
        role: "staff"
      })

    OperatorRepo.insert!(%Instantflow.Access.Grant{
      organization_id: c.b.id,
      membership_id: member_b.id,
      department_id: member_b.department_id,
      role: "counselor"
    })

    counselor_b = Identity.scope(f.counselor.user_id, c.b.id)
    assert {:error, :not_found} = WorkflowRuntime.get(counselor_b, id)

    assert Instantflow.WorkflowCatalog.Views.search(counselor_b, f.version.workflow_id, "triage").total ==
             0

    assert {:error, :invalid_assignee} =
             Instantflow.IncidentFixtures.assign(f.dean, id, counselor_b.id, "Outro colégio")

    assert Repo.all(Instantflow.Collaboration.Assignment) == []

    assert {:ok, file} =
             Instantflow.PrivateDocuments.upload(
               f.counselor,
               id,
               "support",
               "attachment",
               "apoio.pdf",
               "%PDF-1.4 FICTICIO %%EOF"
             )

    assert {:error, :forbidden} =
             Instantflow.PrivateDocuments.review(f.counselor, file.object_key, true)

    independent = reviewer(c, "document-reviewer")

    {:ok, _} =
      Instantflow.Access.grant(c.a_scope, independent.id, independent.department_id, "counselor")

    assert {:ok, _} =
             Instantflow.IncidentFixtures.assign(
               f.dean,
               id,
               independent.id,
               "Revisão independente"
             )

    assert {:ok, _} = Instantflow.PrivateDocuments.review(independent, file.object_key, true)

    assert {:ok, _} =
             Instantflow.IncidentFixtures.assign(
               f.dean,
               id,
               f.counselor.id,
               "Retomar acompanhamento"
             )

    assert {:error, :not_found} =
             Instantflow.PrivateDocuments.download(counselor_b, file.object_key)

    assert {:ok, data} = WorkflowRuntime.get(f.counselor, id)
    assert Instantflow.Collaboration.Presence.editors(counselor_b, data) == []
  end

  test "exclusive assignment revocation commits before queued counselor save", c do
    {f, id} = incident_runtime(c)
    command = incident_save(f.counselor, id, "support", %{"notes" => "NÃO DEVE SALVAR"})
    receipts = count_receipts(id)
    observer = self()
    supervisor = start_supervised!(Task.Supervisor)

    revoker =
      Task.Supervisor.async_nolink(supervisor, fn ->
        Repo.put_dynamic_repo(c.runtime)

        Repo.transaction(fn ->
          result =
            Instantflow.IncidentFixtures.assign(f.dean, id, nil, "Revogação antes da gravação")

          send(observer, :assignment_gate_held)

          receive do
            :commit -> result
          after
            5000 -> Repo.rollback(:barrier_timeout)
          end
        end)
      end)

    assert_receive :assignment_gate_held, 5000

    writer =
      Task.Supervisor.async_nolink(supervisor, fn ->
        Repo.put_dynamic_repo(c.runtime)
        WorkflowRuntime.command(f.counselor, command)
      end)

    connection =
      start_supervised!(
        Supervisor.child_spec({Postgrex, c.owner_config ++ [database: c.database]},
          id: make_ref()
        )
      )

    assert wait_for_waiters(connection, c.database, 1, 1000)
    send(revoker.pid, :commit)
    assert {:ok, {:ok, _}} = Task.await(revoker)
    assert {:error, :forbidden} = Task.await(writer)
    assert count_receipts(id) == receipts + 1

    assert OperatorRepo.get_by!(Instantflow.WorkflowRuntime.Section,
             ticket_id: id,
             key: "support"
           ).values == %{}
  end

  test "calculation leases and duplicate finalization use real runtime connections and preserve tenant boundaries",
       c do
    alias Instantflow.Calculations.{Catalogue, Demo, Runner, Run}
    alias Instantflow.Calculations
    Application.put_env(:instantflow, :calculation_execution, true)
    Application.put_env(:instantflow, :calculation_runner, Instantflow.CalculationFixtures)

    on_exit(fn ->
      Application.delete_env(:instantflow, :calculation_execution)
      Application.delete_env(:instantflow, :calculation_runner)
      Application.delete_env(:instantflow, :calculation_test_observer)
    end)

    OperatorRepo.query!(
      "UPDATE calculation_switch SET enabled = true, generation = generation + 1"
    )

    for role <- ~w(python_author python_reviewer python_source python_binder python_execute) do
      assert {:ok, _} =
               Instantflow.Access.grant(c.a_scope, c.a_scope.id, c.a_scope.department_id, role)
    end

    attrs = Demo.attributes(String.duplicate("a", 64))
    {:ok, script} = Catalogue.register(c.a_scope, attrs)
    assert {:ok, :verified} = Catalogue.verify(c.a_scope, script.id)
    assert {:ok, :ok} = Catalogue.activate(c.a_scope, script.id, true)
    definition = Demo.definition(script.key, script.digest)

    bindings = %{
      "roles" => %{"requester" => ["admin"], "reviewer" => ["admin"]},
      "departments" => %{"responsible" => c.a_scope.department_id}
    }

    {:ok, version} = WorkflowCatalog.publish(c.a_scope, definition, bindings)

    {:ok, created} =
      WorkflowRuntime.command(c.a_scope, %{
        "operation" => "create",
        "key" => Ecto.UUID.generate(),
        "workflow_id" => version.workflow_id
      })

    id = created["ticket_id"]
    {:ok, _} = Instantflow.WorkflowFixtures.save(c.a_scope, id, hd(attrs["fixtures"])["input"])
    {:ok, _} = Instantflow.WorkflowFixtures.transition(c.a_scope, id, "calculate")
    assert {:ok, []} = Tenant.raw(c.b.id, fn -> Repo.all(Run) end)
    assert {:error, :empty} = Calculations.claim(c.b.id)
    assert {:error, :forbidden} = Catalogue.source(c.b_scope, script.id)
    supervisor = start_supervised!(Supervisor.child_spec(Task.Supervisor, id: make_ref()))

    tasks =
      for _ <- 1..2 do
        Task.Supervisor.async_nolink(supervisor, fn ->
          Repo.put_dynamic_repo(c.runtime)
          Calculations.claim(c.a.id)
        end)
      end

    claims = Enum.map(tasks, &Task.await/1)
    assert [{:ok, {run, actual_script}}] = Enum.filter(claims, &match?({:ok, {%Run{}, _}}, &1))
    assert Enum.count(claims, &match?({:error, _}, &1)) == 1
    request = Runner.request(actual_script, run.snapshot, run.id, run.fence)
    {:ok, response} = Instantflow.CalculationFixtures.execute(request)
    # Hold the ticket lock so both independent finalizers queue before either can commit.
    connection =
      start_supervised!(
        Supervisor.child_spec({Postgrex, c.owner_config ++ [database: c.database]},
          id: make_ref()
        )
      )

    Postgrex.query!(connection, "BEGIN")
    Postgrex.query!(connection, "SELECT id FROM tickets WHERE id=$1 FOR UPDATE", [id])

    finalizers =
      for _ <- 1..2 do
        Task.Supervisor.async_nolink(supervisor, fn ->
          Repo.put_dynamic_repo(c.runtime)
          Calculations.finalize(c.a.id, run.id, run.fence, request, {:ok, response})
        end)
      end

    assert wait_for_waiters(connection, c.database, 2, 1000)
    Postgrex.query!(connection, "COMMIT")
    results = Enum.map(finalizers, &Task.await/1)
    assert Enum.sort(results) == Enum.sort([{:ok, "succeeded"}, {:error, :stale_attempt}])

    assert OperatorRepo.get_by!(Instantflow.WorkflowRuntime.Section,
             ticket_id: id,
             key: "quotation"
           ).values["total_cents"] == 402_000

    assert OperatorRepo.aggregate(
             from(a in Instantflow.Calculations.Attempt, where: a.run_id == ^run.id),
             :count
           ) == 1

    # A slow external runner holds no transaction or ticket lock and cannot block refresh delivery.
    {:ok, second} =
      WorkflowRuntime.command(c.a_scope, %{
        "operation" => "create",
        "key" => Ecto.UUID.generate(),
        "workflow_id" => version.workflow_id
      })

    second_id = second["ticket_id"]

    {:ok, _} =
      Instantflow.WorkflowFixtures.save(c.a_scope, second_id, hd(attrs["fixtures"])["input"])

    {:ok, _} = Instantflow.WorkflowFixtures.transition(c.a_scope, second_id, "calculate")
    Application.put_env(:instantflow, :calculation_runner, Instantflow.BlockingCalculationRunner)
    Application.put_env(:instantflow, :calculation_test_observer, self())

    slow =
      Task.Supervisor.async_nolink(supervisor, fn ->
        Repo.put_dynamic_repo(c.runtime)
        Calculations.process(c.a.id)
      end)

    assert_receive {:runner_waiting, runner_pid, false}, 5000
    assert {:ok, _} = WorkflowRuntime.get(c.a_scope, second_id)
    assert is_list(Delivery.drain())
    send(runner_pid, :release)
    assert {:ok, "succeeded"} = Task.await(slow)

    assert_raise Postgrex.Error, fn ->
      Tenant.raw(c.a.id, fn ->
        Repo.query!("UPDATE calculation_scripts SET source = 'changed' WHERE id = $1", [script.id])
      end)
    end

    # The runtime can lock the control row, but can never enable it.
    assert {:error, %Postgrex.Error{postgres: %{code: :insufficient_privilege}}} =
             Repo.query("UPDATE calculation_switch SET enabled = true")
  end

  defp count_receipts(id),
    do:
      OperatorRepo.aggregate(
        from(r in Instantflow.WorkflowRuntime.Receipt, where: r.ticket_id == ^id),
        :count
      )

  defp race(c, locked_row, commands) do
    connection =
      start_supervised!(
        Supervisor.child_spec({Postgrex, c.owner_config ++ [database: c.database]},
          id: make_ref()
        )
      )

    Postgrex.query!(connection, "BEGIN")

    case locked_row do
      {:workflow, id} ->
        Postgrex.query!(connection, "SELECT id FROM workflows WHERE id=$1 FOR UPDATE", [id])

      id ->
        Postgrex.query!(connection, "SELECT id FROM tickets WHERE id=$1 FOR UPDATE", [id])
    end

    supervisor = start_supervised!(Supervisor.child_spec(Task.Supervisor, id: make_ref()))

    tasks =
      Enum.map(commands, fn command ->
        Task.Supervisor.async_nolink(supervisor, fn ->
          Repo.put_dynamic_repo(c.runtime)

          {actor, value} =
            case command do
              {actor, value} -> {actor, value}
              value -> {c.a_scope, value}
            end

          WorkflowRuntime.command(actor, value)
        end)
      end)

    assert wait_for_waiters(connection, c.database, length(tasks), 1000)
    Postgrex.query!(connection, "COMMIT")
    Enum.map(tasks, &Task.await/1)
  end

  defp wait_for_waiters(_, _, _, 0), do: false

  defp wait_for_waiters(connection, database, expected, remaining) do
    [[count]] =
      Postgrex.query!(
        connection,
        "SELECT count(*) FROM pg_stat_activity WHERE datname=$1 AND usename='instantflow_runtime' AND wait_event_type='Lock'",
        [database]
      ).rows

    count >= expected or wait_for_waiters(connection, database, expected, remaining - 1)
  end

  test "operational commands race on real runtime connections without duplicate visits or batches",
       c do
    alias Instantflow.Operations
    actor = c.a_scope
    Instantflow.OperationsFixtures.install_operations(actor)
    {:ok, resource} = operations_command(actor, "add_resource", %{"name" => "Mesa 08"})

    {:ok, product} =
      operations_command(actor, "save_product", %{
        "name" => "Sopa",
        "category" => "Pratos",
        "destination" => "Cozinha",
        "price" => 2550
      })

    open = %{
      "operation" => "open_session",
      "resource_id" => resource["id"],
      "responsible_actor" => "Carlos",
      "business_date" => Date.to_iso8601(Operations.today(actor))
    }

    supervisor = start_supervised!({Task.Supervisor, []})
    parent = self()

    tasks =
      for n <- 1..2 do
        Task.Supervisor.async_nolink(supervisor, fn ->
          Repo.put_dynamic_repo(c.runtime)
          send(parent, {:ready_operation, self()})

          receive do
            :go -> Operations.command(actor, Map.merge(open, %{"key" => "open-#{n}"}))
          end
        end)
      end

    for _ <- tasks do
      assert_receive {:ready_operation, pid}
      send(pid, :go)
    end

    results = Enum.map(tasks, &Task.await(&1, 10_000))
    assert Enum.count(results, &match?({:ok, _}, &1)) == 1
    assert Enum.count(results, &(&1 == {:error, :occupied})) == 1
    {:ok, session} = Enum.find(results, &match?({:ok, _}, &1))
    p = hd(Operations.workspace(actor, Operations.today(actor)).products)

    command = %{
      "operation" => "submit_batch",
      "key" => "duplicate-batch",
      "session_id" => session["id"],
      "lines" => [
        %{"product_id" => product["id"], "product_revision" => p.revision, "quantity" => 2}
      ]
    }

    tasks =
      for _ <- 1..2 do
        Task.Supervisor.async_nolink(supervisor, fn ->
          Repo.put_dynamic_repo(c.runtime)
          send(parent, {:ready_batch, self()})

          receive do
            :go -> Operations.command(actor, command)
          end
        end)
      end

    pids =
      for _ <- tasks do
        assert_receive {:ready_batch, pid}
        pid
      end

    Enum.each(pids, &send(&1, :go))
    [first, second] = Enum.map(tasks, &Task.await(&1, 10_000))
    assert first == second
    assert {:ok, _} = first
    assert %{total: 5100, batches: [_]} = Operations.visit(actor, session["id"])
    assert {:ok, []} = Tenant.raw(c.b.id, fn -> Repo.all(Instantflow.Operations.Product) end)
    assert Repo.all(Instantflow.Operations.Product) == []

    assert {:ok, %{rows: [["instantflow_runtime", false, false]]}} =
             Tenant.raw(c.a.id, fn ->
               Repo.query!(
                 "SELECT current_user, rolsuper, rolbypassrls FROM pg_roles WHERE rolname=current_user"
               )
             end)

    for schema <- [
          Instantflow.Operations.Resource,
          Instantflow.Operations.Session,
          Instantflow.Operations.Batch,
          Instantflow.Operations.Line,
          Instantflow.Operations.Receipt,
          Instantflow.Operations.DayClose
        ] do
      assert {:ok, []} = Tenant.raw(c.b.id, fn -> Repo.all(schema) end)
      assert Repo.all(schema) == []
    end
  end

  test "declared participant revocation fences queued writes and references on real connections",
       c do
    alias Instantflow.{BuilderFixtures, Participants}
    visitor = reviewer(c, "declared-participant")
    definition = BuilderFixtures.document_definition()

    bindings = %{
      "roles" => %{"requester" => ["admin"], "reviewer" => ["admin"], "visitor" => ["staff"]},
      "departments" => %{"responsible" => c.a_scope.department_id}
    }

    version = BuilderFixtures.install(c.a_scope, definition, bindings)

    {:ok, result} =
      WorkflowRuntime.command(c.a_scope, %{
        "operation" => "create",
        "workflow_id" => version.workflow_id,
        "key" => Ecto.UUID.generate()
      })

    id = result["ticket_id"]

    for {operation, revision} <- [{"create", 0}, {"verify", 1}] do
      assert {:ok, _} =
               Participants.command(
                 c.a_scope,
                 BuilderFixtures.participant_command(id, visitor.id, operation, revision)
               )
    end

    assert {:error, :not_found} =
             Participants.command(
               c.a_scope,
               BuilderFixtures.participant_command(id, c.b_scope.id, "create", 0)
             )

    assert {:ok, []} =
             Tenant.raw(c.b.id, fn -> Repo.all(Instantflow.Participants.Relationship) end)

    assert Repo.all(Instantflow.Participants.Relationship) == []
    {:ok, data} = WorkflowRuntime.get(visitor, id)
    section = hd(data.sections)

    write = %{
      "operation" => "save_section",
      "ticket_id" => id,
      "section" => section.key,
      "values" => %{"description" => "Não deve persistir"},
      "key" => Ecto.UUID.generate(),
      "expected_stage_revision" => data.ticket.stage_revision,
      "expected_section_revision" => section.revision
    }

    {:ok, document} =
      Instantflow.PrivateDocuments.upload(
        visitor,
        id,
        "customer_details",
        "evidence",
        "synthetic.pdf",
        Instantflow.EnrollmentFixtures.pdf()
      )

    {:ok, _} = Instantflow.PrivateDocuments.review(c.a_scope, document.object_key, true)

    [{_, reference}] =
      Instantflow.Participants.Directory.options(c.a_scope, id, "request", "contact")

    {:ok, internal} = WorkflowRuntime.get(c.a_scope, id)

    manager_write =
      Instantflow.CollaborationFixtures.section_command(internal, "request", %{
        "contact" => reference
      })

    observer = self()
    supervisor = start_supervised!(Task.Supervisor)

    revoker =
      Task.Supervisor.async_nolink(supervisor, fn ->
        Repo.put_dynamic_repo(c.runtime)

        Repo.transaction(fn ->
          result =
            Participants.command(
              c.a_scope,
              BuilderFixtures.participant_command(id, visitor.id, "revoke", 2)
            )

          send(observer, :participant_gate_held)

          receive do
            :commit -> result
          after
            5000 -> Repo.rollback(:barrier_timeout)
          end
        end)
      end)

    assert_receive :participant_gate_held, 5000

    writer =
      Task.Supervisor.async_nolink(supervisor, fn ->
        Repo.put_dynamic_repo(c.runtime)
        WorkflowRuntime.command(visitor, write)
      end)

    manager_writer =
      Task.Supervisor.async_nolink(supervisor, fn ->
        Repo.put_dynamic_repo(c.runtime)
        WorkflowRuntime.command(c.a_scope, manager_write)
      end)

    file_reader =
      Task.Supervisor.async_nolink(supervisor, fn ->
        Repo.put_dynamic_repo(c.runtime)
        Instantflow.PrivateDocuments.download(visitor, document.object_key)
      end)

    connection =
      start_supervised!(
        Supervisor.child_spec(
          {Postgrex, c.owner_config ++ [database: c.database]},
          id: :participant_observer
        )
      )

    assert wait_for_waiters(connection, c.database, 3, 1000)
    send(revoker.pid, :commit)
    assert {:ok, {:ok, _}} = Task.await(revoker)
    assert {:error, :forbidden} = Task.await(writer)
    assert {:error, :invalid_reference} = Task.await(manager_writer)
    assert {:error, :not_found} = Task.await(file_reader)
    assert {:error, :not_found} = WorkflowRuntime.get(visitor, id)
    assert count_receipts(id) == 6
  end

  defp operations_command(actor, operation, attrs) do
    Instantflow.Operations.command(
      actor,
      Map.merge(attrs, %{"operation" => operation, "key" => Ecto.UUID.generate()})
    )
  end
end
