defmodule Instantflow.Demo.SchoolReview do
  @moduledoc "Operator entry point for the three isolated school demonstration organizations."
  import Ecto.Query
  alias Instantflow.{Identity, OperatorRepo, Organizations, Repo, WorkflowCatalog}
  alias Instantflow.Access, as: Roles
  alias Instantflow.Demo.Scenario
  alias Instantflow.Identity.{Membership, Organization, User}
  alias Instantflow.Organizations.Operator
  alias Instantflow.WorkflowCatalog.{Version, Workflow}

  @lanes ~w(gravacao banca1 banca2)
  @names %{"gravacao" => "Gravação", "banca1" => "Banca 1", "banca2" => "Banca 2"}
  @key "visita_pedagogica"
  @operator "school-review-v1"
  @people [
    {"ana", "Ana Luísa Martins", "Docência", "requester"},
    {"bia", "Beatriz Ferreira", "Coordenação pedagógica", "reviewer"}
  ]

  def run! do
    targets =
      for name <- ~w(OPERATOR_DATABASE_URL DATABASE_URL) do
        uri = name |> System.fetch_env!() |> URI.parse()
        {uri.host, uri.port || 5432, uri.path}
      end

    if Enum.uniq(targets) != [hd(targets)],
      do: raise("Runtime and operator database targets differ")

    Application.load(:instantflow)
    endpoint = Application.fetch_env!(:instantflow, InstantflowWeb.Endpoint)

    Application.put_env(
      :instantflow,
      InstantflowWeb.Endpoint,
      Keyword.put(endpoint, :server, false)
    )

    for worker <- [:delivery_worker, :maintenance_worker, :calculation_worker],
        do: Application.put_env(:instantflow, worker, false)

    Logger.configure(level: :warning)
    {:ok, _} = Application.ensure_all_started(:instantflow)

    passwords =
      Map.new(@lanes, fn lane ->
        password =
          System.get_env("SCHOOL_DEMO_PASSWORD_" <> String.upcase(lane)) ||
            System.fetch_env!("SCHOOL_DEMO_PASSWORD")

        validate_password!(password)
        {lane, password}
      end)

    {:ok, :ok, _} =
      Ecto.Migrator.with_repo(OperatorRepo, fn _ ->
        Enum.each(@lanes, fn lane ->
          inventory = install!(lane, Map.fetch!(passwords, lane))
          IO.puts(Jason.encode!(inventory))
        end)
      end)

    :ok
  end

  def install!(lane, password) when lane in @lanes do
    validate_password!(password)
    slug = "escola-" <> lane

    # This lock spans the committed control-plane bootstrap and the separate runtime transaction.
    OperatorRepo.checkout(fn ->
      OperatorRepo.query!("SELECT pg_advisory_lock(710340, hashtext($1))", [slug])

      try do
        # Refuse identity collisions before creating an organization or issuing a bootstrap invite.
        unless OperatorRepo.get_by(Organization, slug: slug) do
          emails = Enum.map(~w(gestao ana bia), &email(&1, lane))

          if OperatorRepo.exists?(from u in User, where: u.email in ^emails),
            do: raise("A demo email already belongs to another account: #{slug}")
        end

        %{organization: org, token: issued} =
          Operator.provision(
            @operator,
            slug,
            "Colégio Ipê Amarelo · " <> Map.fetch!(@names, lane),
            email("gestao", lane),
            slug <> "-review-v1"
          )
          |> ok!()

        if org.status != "active", do: raise("Organization is suspended: #{slug}")
        admin_email = email("gestao", lane)

        unless OperatorRepo.get_by(User, email: admin_email) do
          token =
            issued ||
              ok!(Operator.reissue_bootstrap(@operator, slug, admin_email, Ecto.UUID.generate())).token

          # Accepting identities, creating roles, publishing and seeding commit together.
          ok!(Repo.transaction(fn -> populate!(org, lane, token, password) end))
        end

        check!(org, lane, password)
      after
        OperatorRepo.query!("SELECT pg_advisory_unlock(710340, hashtext($1))", [slug])
      end
    end)
  end

  defp populate!(org, lane, token, password) do
    admin =
      accept!(org, token, "Helena Nogueira", Base.url_encode64(:crypto.strong_rand_bytes(32)))

    dept = ok!(Identity.create_department(admin, %{"name" => "Equipe pedagógica"}))

    profiles =
      Enum.map(@people, fn {local, name, title, binding} ->
        role = ok!(Roles.create_role(admin, %{"name" => title, "permissions" => []}))
        attrs = %{"email" => email(local, lane), "role" => "staff", "department_id" => dept.id}
        invitation = ok!(Identity.invite(admin, attrs))
        member = accept!(org, invitation.token, name, password)
        ok!(Roles.grant(admin, member.id, dept.id, role.key))
        {binding, role.key, member}
      end)

    bindings = %{
      "departments" => %{"review_department" => dept.id},
      "roles" => Map.new(profiles, fn {binding, key, _} -> {binding, [key]} end)
    }

    version = ok!(WorkflowCatalog.publish(admin, definition(), bindings))
    [{_, _, teacher}, {_, _, coordinator}] = profiles

    for {stage, summary, purpose} <- [
          {"review", "7º B no Museu de História",
           "Comparar mapas da cidade antes e depois da ferrovia."},
          {"approved", "8º A no Jardim Botânico",
           "Identificar espécies da mata atlântica na trilha acessível."}
        ] do
      key = "school-review-v1:" <> stage

      Scenario.case!(teacher, version, key, fn id ->
        Scenario.save!(
          teacher,
          id,
          "request",
          %{"summary" => summary, "justification" => purpose},
          key <> ":save"
        )

        Scenario.transition!(teacher, id, "submit", key <> ":submit")

        if stage == "approved",
          do: Scenario.transition!(coordinator, id, "approve", key <> ":approve")
      end)
    end
  end

  defp accept!(org, token, name, password) do
    user = ok!(Identity.accept_invitation(token, %{name: name, password: password}))
    Identity.scope(user.id, org.id)
  end

  # Replay validates local provenance and the actual evaluator credentials. It never repairs
  # revocations, replaces changed bindings, changes credentials or rewinds a reviewer’s records.
  defp check!(org, lane, password) do
    workflow = OperatorRepo.get_by!(Workflow, organization_id: org.id, key: @key)
    version = OperatorRepo.get_by!(Version, workflow_id: workflow.id, number: 1)

    Enum.each(@people, fn {local, _, _, binding} ->
      user = ok!(Identity.authenticate(email(local, lane), password))
      memberships = OperatorRepo.all(from m in Membership, where: m.user_id == ^user.id)

      unless match?(
               [%{organization_id: id, active: true, role: "staff"}] when id == org.id,
               memberships
             ),
             do: raise("Unexpected membership for #{email(local, lane)}")

      member = Organizations.scope(user, org.slug)

      if binding == "requester" and !WorkflowCatalog.creatable?(member, workflow.id),
        do: raise("School workflow unavailable to the teacher: #{org.slug}")

      [role_key] = version.bindings["roles"][binding]
      dept_id = version.bindings["departments"]["review_department"]

      unless match?(
               [%{role: ^role_key, department_id: ^dept_id, permissions: []}],
               member.grants
             ),
             do: raise("Review grant changed for #{email(local, lane)}")
    end)

    %{
      organization: org.slug,
      workflow_id: workflow.id,
      version: version.number,
      teacher: email("ana", lane),
      coordinator: email("bia", lane)
    }
  end

  defp definition do
    Instantflow.Examples.definition("simple_approval")
    |> Map.merge(%{
      "template_key" => @key,
      "name" => "Autorização de visita pedagógica",
      "description" =>
        "A docência propõe uma saída de turma e a coordenação avalia seu objetivo pedagógico."
    })
    |> put_in(["sections", Access.at!(0), "label"], "Plano de visita")
    |> put_in(
      ["sections", Access.at!(0), "fields", Access.at!(0), "label"],
      "Turma e destino"
    )
    |> put_in(
      ["sections", Access.at!(0), "fields", Access.at!(1), "label"],
      "Objetivo pedagógico"
    )
    |> update_in(["transitions"], fn edges ->
      Enum.map(edges, fn
        %{"key" => "submit"} = edge -> Map.put(edge, "actions", [])
        %{"key" => "approve"} = edge -> Map.delete(edge, "guard")
        edge -> edge
      end)
    end)
  end

  defp validate_password!(password) do
    unless is_binary(password) and String.length(password) in 12..128,
      do: raise(ArgumentError, "School demo passwords must contain 12–128 characters")
  end

  defp email(local, lane), do: local <> "@" <> lane <> ".example"
  defp ok!({:ok, value}), do: value

  defp ok!({:error, %Ecto.Changeset{} = cs}),
    do: raise("School demo validation failed: #{inspect(cs.errors)}")

  defp ok!({:error, reason}), do: raise("School demo operation failed: #{inspect(reason)}")
end
