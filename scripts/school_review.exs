defmodule Instantflow.Demo.SchoolReview do
  @moduledoc "Operator entry point for the three isolated school demonstration organizations."
  import Ecto.Query

  alias Instantflow.{
    Identity,
    OperatorRepo,
    Organizations,
    Participants,
    Repo,
    WorkflowCatalog,
    WorkflowRuntime
  }

  alias Instantflow.Access, as: Roles
  alias Instantflow.Demo.Scenario
  alias Instantflow.Identity.{Membership, Organization, User}
  alias Instantflow.Organizations.Operator
  alias Instantflow.WorkflowCatalog.{Version, Workflow}
  alias Instantflow.WorkflowRuntime.{ParticipantPages, Receipt}

  @lanes ~w(gravacao banca1 banca2)
  @names %{"gravacao" => "Gravação", "banca1" => "Banca 1", "banca2" => "Banca 2"}
  @key "visita_pedagogica"
  @guardians [
    {"familia", "Luciana Martins", "Rafael Martins", "resposta"},
    {"familia.duarte", "Marcos Duarte", "Helena Duarte", "recusada"}
  ]
  @operator "school-review-v1"
  @people [
    {"ana", "Ana Luísa Martins", "Docência", "requester"},
    {"bia", "Beatriz Ferreira", "Coordenação pedagógica", "reviewer"}
  ]

  def run!(family_template_path \\ nil) do
    family_definition =
      family_template_path && family_template_path |> File.read!() |> Jason.decode!()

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
          inventory = install!(lane, Map.fetch!(passwords, lane), family_definition)
          IO.puts(Jason.encode!(inventory))
        end)
      end)

    :ok
  end

  def install!(lane, password, family_definition \\ nil) when lane in @lanes do
    validate_password!(password)
    slug = "escola-" <> lane

    # This lock spans the committed control-plane bootstrap and the separate runtime transaction.
    OperatorRepo.checkout(fn ->
      OperatorRepo.query!("SELECT pg_advisory_lock(710340, hashtext($1))", [slug])

      try do
        # Refuse identity collisions before creating an organization or issuing a bootstrap invite.
        unless OperatorRepo.get_by(Organization, slug: slug) do
          emails = Enum.map(~w(gestao ana bia), &email(&1, lane))

          if OperatorRepo.exists?(from(u in User, where: u.email in ^emails)),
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

        base = check!(org, lane, password)

        if family_definition do
          Map.put(
            base,
            :individual,
            family!(org, lane, password, family_definition, base.workflow_id)
          )
        else
          base
        end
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
      memberships = OperatorRepo.all(from(m in Membership, where: m.user_id == ^user.id))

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

  # The approved plan stays pinned to its original version. The individual decision is a
  # separate ticket. The reference is the same field a coordinator fills through the UI.
  defp family!(org, lane, password, definition, school_workflow_id) do
    key = "autorizacao_individual_visita"
    true = definition["template_key"] == key
    :ok = Instantflow.WorkflowCatalog.Definition.validate(definition)
    version = OperatorRepo.get_by!(Version, workflow_id: school_workflow_id, number: 1)
    admin = member!(org, email("gestao", lane), "admin")
    coordinator = member!(org, email("bia", lane), "staff")
    teacher = member!(org, email("ana", lane), "staff")
    parent_id = seeded_id!(teacher, "school-review-v1:approved")
    %{ticket: parent, sections: sections} = ok!(WorkflowRuntime.get(coordinator, parent_id))
    true = parent.workflow_version_id == version.id and parent.stage == "approved"

    true =
      Enum.any?(
        sections,
        &(&1.key == "request" and &1.values["summary"] == "8º A no Jardim Botânico")
      )

    bindings = %{
      "roles" => %{
        "coordenacao" => version.bindings["roles"]["reviewer"],
        "responsavel" => ["external"]
      },
      "departments" => %{"equipe" => version.bindings["departments"]["review_department"]}
    }

    unless OperatorRepo.get_by(Workflow, organization_id: org.id, key: key) do
      emails = Enum.map(@guardians, fn {local, _, _, _} -> email(local, lane) end)

      if OperatorRepo.exists?(from(u in User, where: u.email in ^emails)),
        do: raise("Demo family email already in use: #{org.slug}")

      ok!(
        Repo.transaction(fn ->
          published = ok!(WorkflowCatalog.publish(admin, definition, bindings))

          Enum.each(@guardians, fn guardian ->
            seed_family!(admin, coordinator, org, lane, password, published, parent_id, guardian)
          end)
        end)
      )
    end

    workflow = OperatorRepo.get_by!(Workflow, organization_id: org.id, key: key)
    [pinned] = OperatorRepo.all(from(v in Version, where: v.workflow_id == ^workflow.id))

    true =
      pinned.definition == definition and pinned.bindings == bindings and
        WorkflowCatalog.creatable?(coordinator, workflow.id)

    ok!(Identity.authenticate(email("familia", lane), password))

    entries =
      Enum.map(@guardians, fn {local, _, student, _} ->
        verify_family!(org, lane, coordinator, parent_id, pinned, local, student)
      end)

    [{family, own, stage}, {other, foreign, "recusada"}] = entries
    true = stage in ["resposta", "autorizada", "recusada"]
    {:error, :not_found} = ParticipantPages.get(family, workflow.id, "familia", foreign)
    {:error, :not_found} = ParticipantPages.get(other, workflow.id, "familia", own)

    %{
      workflow_id: workflow.id,
      version: pinned.number,
      approved_visit: parent_id,
      login: email("familia", lane),
      student_record: own,
      stage: stage,
      declined_record: foreign
    }
  end

  defp seed_family!(
         admin,
         coordinator,
         org,
         lane,
         password,
         published,
         parent_id,
         {local, name, student, stage}
       ) do
    attrs = %{
      "email" => email(local, lane),
      "role" => "external",
      "department_id" => coordinator.department_id
    }

    invite = ok!(Identity.invite(admin, attrs))

    secret =
      if local == "familia",
        do: password,
        else: Base.url_encode64(:crypto.strong_rand_bytes(32))

    family = accept!(org, invite.token, name, secret)
    receipt = "school-family-v1:" <> local

    Scenario.case!(coordinator, published, receipt, fn id ->
      Scenario.save!(
        coordinator,
        id,
        "convite",
        %{
          "estudante" => student,
          "destino" => "Jardim Botânico",
          "data" => "2026-12-09",
          "orientacoes" =>
            "Encontro na escola às 8h. Retorno previsto às 12h. Levar água e calçado fechado."
        },
        receipt <> ":convite"
      )

      Scenario.save!(
        coordinator,
        id,
        "controle",
        %{"registro" => parent_id},
        receipt <> ":controle"
      )

      Scenario.transition!(coordinator, id, "abrir", receipt <> ":abrir")

      for {operation, revision} <- [{"create", 0}, {"verify", 1}] do
        ok!(
          Participants.command(coordinator, %{
            "operation" => operation,
            "relationship" => "familia",
            "ticket_id" => id,
            "membership_id" => family.id,
            "expected_revision" => revision,
            "key" => receipt <> ":" <> operation
          })
        )
      end

      if stage == "recusada" do
        portal = ok!(ParticipantPages.get(family, published.workflow_id, "familia", id))

        ok!(
          ParticipantPages.transition(
            family,
            published.workflow_id,
            "familia",
            id,
            "recusar",
            portal.revision,
            nil,
            receipt <> ":recusar"
          )
        )
      end
    end)
  end

  defp verify_family!(org, lane, coordinator, parent_id, pinned, local, student) do
    family = member!(org, email(local, lane), "external")
    true = family.grants == []
    id = seeded_id!(coordinator, "school-family-v1:" <> local)
    data = ok!(WorkflowRuntime.get(coordinator, id))
    true = data.ticket.workflow_version_id == pinned.id

    true =
      Enum.any?(data.sections, &(&1.key == "controle" and &1.values["registro"] == parent_id))

    portal = ok!(ParticipantPages.get(family, pinned.workflow_id, "familia", id))

    true =
      portal.history == [] and
        Enum.all?(portal.fields, &(&1.section == "convite" and !&1.editable?))

    true = Enum.any?(portal.fields, &(&1.key == "estudante" and &1.value == student))
    {family, id, data.ticket.stage}
  end

  defp member!(org, address, role) do
    user = OperatorRepo.get_by!(User, email: address, active: true)

    [%{organization_id: id, active: true, role: ^role}] =
      OperatorRepo.all(from(m in Membership, where: m.user_id == ^user.id))

    true = id == org.id
    Identity.scope(user.id, org.id)
  end

  defp seeded_id!(actor, key) do
    OperatorRepo.get_by!(Receipt,
      organization_id: actor.organization_id,
      actor_id: actor.user_id,
      operation: "create",
      key: key
    ).ticket_id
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
