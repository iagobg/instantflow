# With MIX_ENV=test and a fresh MIX_TEST_PARTITION=_participant_browser_<suffix>,
# run mix ecto.create -r Instantflow.OperatorRepo, mix ecto.migrate -r Instantflow.OperatorRepo,
# mix instantflow.db_roles and mix assets.deploy.
# Start with mix run --no-start scripts/rehearse_participant_browser.exs, then run
# node test/browser/participant_collaboration.cjs in another terminal.
alias Instantflow.{BuilderFixtures, EnrollmentFixtures, PrivateDocuments, Repo}

config = Application.fetch_env!(:instantflow, Repo)

unless String.starts_with?(config[:database], "instantflow_test_participant_browser_"),
  do: raise("Prepare a disposable participant browser test database first.")

Application.put_env(:instantflow, Repo, Keyword.put(config, :pool, DBConnection.ConnectionPool))
Application.put_env(:instantflow, :delivery_worker, true)

port = String.to_integer(System.get_env("PARTICIPANT_BROWSER_PORT", "4123"))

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
f = EnrollmentFixtures.enrollment_fixture()
id = f.enrollment.id

peer =
  BuilderFixtures.invite_external(f.admin, "second-guardian-#{Ecto.UUID.generate()}@example.test")

EnrollmentFixtures.link(f.admin, peer, id)

{:ok, document} =
  EnrollmentFixtures.upload(f.parent, id, "comprovante.pdf", EnrollmentFixtures.pdf())

{:ok, _} = PrivateDocuments.review(f.admin, document.object_key, true)

{:ok, _} =
  EnrollmentFixtures.parent_save(f, EnrollmentFixtures.parent_values(document.object_key))

fixture = %{
  port: bound_port,
  email: f.parent.user.email,
  staff_email: f.admin.user.email,
  staff_path: "/o/#{f.admin.organization.slug}/solicitacoes/#{id}",
  peer_email: peer.user.email,
  path:
    "/o/#{f.parent.organization.slug}/processos/#{f.version.workflow_id}/participacao/family_portal/registros/#{id}"
}

path =
  System.get_env(
    "PARTICIPANT_BROWSER_FIXTURE",
    Path.expand("../.local/participant-browser-fixture.json", __DIR__)
  )

File.mkdir_p!(Path.dirname(path))
File.write!(path, Jason.encode!(fixture))
IO.puts("Participant browser fixture ready on 127.0.0.1:#{bound_port}")
receive do: (:stop -> :ok)
