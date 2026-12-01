# Invoked by run.sh after migrations in its private loopback cluster.
alias Instantflow.{Identity, OperatorRepo, Repo}
alias InstantflowWeb.Endpoint
config = Repo.config()

unless Mix.env() == :test and config[:hostname] == "127.0.0.1" and
         config[:database] == "instantflow_test" and is_nil(Process.whereis(Repo)) do
  raise "Requires the isolated loopback test database in a fresh VM"
end

Application.put_env(
  :instantflow,
  Repo,
  Keyword.merge(config,
    username: "instantflow_runtime",
    password: System.fetch_env!("RUNTIME_DB_PASSWORD"),
    pool: DBConnection.ConnectionPool,
    pool_size: 10
  )
)

Logger.configure(level: :warning)
Application.put_env(:instantflow, :delivery_worker, true)
Application.put_env(:instantflow, :maintenance_worker, false)

Application.put_env(
  :instantflow,
  Endpoint,
  Application.fetch_env!(:instantflow, Endpoint)
  |> Keyword.merge(server: true, http: [ip: {127, 0, 0, 1}, port: 0], check_origin: false)
)

{:ok, _} = Application.ensure_all_started(:instantflow)
{:ok, _} = OperatorRepo.start_link()
0 = OperatorRepo.aggregate(Identity.Organization, :count)

[["instantflow_runtime", false, false]] =
  Repo.query!(
    "SELECT current_user, rolsuper, rolbypassrls FROM pg_roles WHERE rolname=current_user"
  ).rows

Code.require_file("scripts/school_review.exs")
password = Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)

for lane <- ["gravacao", "banca1"], do: Instantflow.Demo.SchoolReview.install!(lane, password)

{:ok, {{127, 0, 0, 1}, port}} = Endpoint.server_info(:http)

{log, status} =
  System.cmd(
    System.find_executable("node") || raise("Node.js is required"),
    [
      "scripts/role_evidence/browser.cjs",
      Integer.to_string(port),
      System.fetch_env!("EVIDENCE_OUTPUT")
    ],
    env: [{"LOCAL_BENCH_PASSWORD", password}],
    stderr_to_stdout: true
  )

IO.write(log)
if status != 0, do: raise("Browser benchmark failed")
