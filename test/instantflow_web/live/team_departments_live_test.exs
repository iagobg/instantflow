defmodule InstantflowWeb.TeamDepartmentsLiveTest do
  use InstantflowWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Instantflow.IdentityFixtures
  alias Instantflow.{Identity, OperatorRepo, Repo}
  alias Instantflow.Access.Role
  alias Instantflow.Identity.{Department, Membership, Organization, User}
  alias Instantflow.WorkflowCatalog.Draft
  alias Instantflow.WorkflowRuntime.Ticket

  @password "fictional-password-123"

  test "a new organization can grant its own editorial roles and complete a cross-department approval" do
    {org, admin} = provision_admin("oficina", "Oficina")
    {:ok, team, _} = live(admin, ~p"/o/oficina/equipe")
    {:ok, models, _} = live(admin, ~p"/o/oficina/modelos")
    refute has_element?(team, "#organization-roles article")
    refute has_element?(team, "select[id^='grant-role-'] option", "Professor")

    models
    |> form("#new-workflow-form", workflow: %{key: "approval", name: "Aprovação interna"})
    |> render_submit()

    draft = Repo.one!(Draft)
    {:ok, editor, _} = live(admin, ~p"/o/oficina/modelos/#{draft.id}")

    preparation = create_department(team, "Preparação", org.id)
    editorial = create_department(team, "Revisão editorial", org.id)

    assert has_element?(
             editor,
             "#mapping-department-responsible option[value='#{editorial.id}']",
             editorial.name
           )

    assert has_element?(team, "select[id^='grant-department-'] option[value='#{editorial.id}']")

    editor
    |> form("#template-metadata", metadata: %{name: "Preparação de roteiro"})
    |> render_change()

    preparer_role = create_role(team, "Preparador", org.id)
    reviewer_role = create_role(team, "Revisor", org.id)

    assert has_element?(
             editor,
             "#mapping-role-reviewer option[value='#{reviewer_role.key}']",
             "Revisor"
           )

    assert has_element?(editor, "#metadata_name[value='Preparação de roteiro']")

    editor
    |> form("#template-metadata", metadata: %{name: "Preparação de roteiro"})
    |> render_submit()

    requester = invite(team, preparation, "Ana Oliveira", "ana@example.test")
    reviewer = invite(team, editorial, "Bruno Pereira", "bruno@example.test")
    grant(team, preparation, "ana@example.test", preparer_role)
    grant(team, editorial, "bruno@example.test", reviewer_role)

    editor
    |> form("#template-mappings",
      mapping: %{
        roles: %{requester: [preparer_role.key], reviewer: [reviewer_role.key]},
        departments: %{responsible: editorial.id},
        assignment: "responsible"
      }
    )
    |> render_submit()

    editor |> element("#publish-template") |> render_click()
    editor |> element("#confirm-publish-template") |> render_click()
    assert has_element?(editor, "#published-version")

    team |> element("#edit-role-#{reviewer_role.key}") |> render_click()
    team |> form("#edit-role-form", role: %{name: "Revisão de roteiros"}) |> render_submit()
    assert has_element?(team, "#organization-role-#{reviewer_role.key}", "Revisão de roteiros")
    assert has_element?(editor, "#published-reviewers", "Revisão de roteiros")

    {:ok, queue, _} = live(requester, ~p"/o/oficina/solicitacoes")
    {:ok, review_queue, _} = live(reviewer, ~p"/o/oficina/solicitacoes")
    refute has_element?(review_queue, "#new-request-form option[value='#{draft.workflow_id}']")

    result =
      queue
      |> form("#new-request-form", request: %{workflow_id: draft.workflow_id})
      |> render_submit()

    {:ok, record, _} = follow_redirect(result, requester)

    record
    |> form("#section-form-request", section: %{summary: "Revisar roteiro de Pelotas"})
    |> render_submit()

    ticket = Repo.one!(Ticket)
    assert ticket.assigned_department_id == editorial.id
    refute has_element?(record, "#review-complete")
    {:ok, review, _} = live(reviewer, ~p"/o/oficina/solicitacoes/#{ticket.id}")
    review |> element("#review-complete") |> render_click()
    review |> form("#transition-form") |> render_submit(%{"transition" => "complete"})
    assert Repo.get!(Ticket, ticket.id).stage == "closed"
  end

  test "a school can recreate its roles and a stale editor cannot undo a permission change" do
    {org, admin} = provision_admin("escola", "Escola")
    {:ok, team, _} = live(admin, ~p"/o/escola/equipe")
    {:ok, peer, _} = live(admin, ~p"/o/escola/equipe")

    teacher = create_role(team, "Professor", org.id)
    head = create_role(team, "Coordenação", org.id, ["finance_view"])
    assert teacher.permissions == []
    assert head.permissions == ["finance_view"]

    team |> element("#edit-role-#{head.key}") |> render_click()
    peer |> element("#edit-role-#{head.key}") |> render_click()

    team
    |> form("#edit-role-form", role: %{permissions: ["finance_allocator", "finance_view"]})
    |> render_submit()

    peer
    |> form("#edit-role-form", role: %{name: "Supervisão", permissions: ["finance_view"]})
    |> render_submit()

    assert has_element?(peer, "#edit-role-form")
    assert has_element?(peer, "#flash-error")
    current = Repo.get!(Role, head.id)
    assert current.name == "Coordenação"
    assert Enum.sort(current.permissions) == ["finance_allocator", "finance_view"]
  end

  test "creation uses current admin rights and the current organization, and validates repeated names",
       %{conn: conn} do
    admin = staff_fixture()
    staff = staff_fixture("staff")
    org = Repo.insert!(%Organization{slug: "aurora", name: "Aurora"})
    base = Repo.insert!(%Department{organization_id: org.id, name: "Sede"})

    Repo.insert!(%Membership{
      organization_id: org.id,
      user_id: admin.user_id,
      department_id: base.id,
      role: "admin"
    })

    {:ok, first, _} = live(login(conn, admin), ~p"/o/horizonte/equipe")
    {:ok, second, _} = live(login(conn, admin), ~p"/o/aurora/equipe")

    first
    |> form("#department-form", department: %{name: "  Projetos  "})
    |> render_submit(%{"department" => %{"organization_id" => org.id}})

    local = Repo.get_by!(Department, organization_id: admin.organization_id, name: "Projetos")
    assert has_element?(first, "#invitation_department_id option[value='#{local.id}']")
    refute has_element?(second, "#invitation_department_id option[value='#{local.id}']")
    first |> form("#department-form", department: %{name: "Projetos"}) |> render_submit()
    assert has_element?(first, "#department_name-errors", "já existe")
    first |> form("#department-form", department: %{name: "   "}) |> render_submit()
    assert has_element?(first, "#department_name-errors")

    first
    |> form("#grant-form-#{staff.id}", grant: %{department_id: local.id, role: "finance"})
    |> render_submit()

    grant =
      Repo.get_by!(Instantflow.Access.Grant,
        department_id: local.id,
        membership_id: staff.id,
        role: "finance"
      )

    assert has_element?(first, "#grant-#{grant.id}", local.name)
    other = create_department(second, "Projetos", org.id)
    refute other.id == local.id
    refute has_element?(first, "#invitation_department_id option[value='#{other.id}']")

    assert {:error, :forbidden} =
             Identity.create_department(%{staff | role: "admin"}, %{"name" => "Forjado"})

    Repo.update!(Ecto.Changeset.change(Repo.get!(Membership, admin.id), role: "staff"))
    assert {:error, :forbidden} = Identity.create_department(admin, %{"name" => "Acesso antigo"})
    first |> form("#department-form", department: %{name: "Acesso antigo"}) |> render_submit()
    assert_redirect(first, "/o/horizonte")
    refute Repo.get_by(Department, name: "Forjado")
    refute Repo.get_by(Department, name: "Acesso antigo")
  end

  defp provision_admin(slug, name) do
    previous = OperatorRepo.put_dynamic_repo(Repo)

    provision =
      try do
        Instantflow.Organizations.Operator.provision(
          "test",
          slug,
          name,
          "admin@example.test",
          "bootstrap"
        )
      after
        OperatorRepo.put_dynamic_repo(previous)
      end

    assert {:ok, %{token: code, organization: org}} = provision
    {org, accept_and_login(code, "Administrador", "admin@example.test")}
  end

  defp create_department(team, name, org_id) do
    team |> form("#department-form", department: %{name: name}) |> render_submit()
    department = Repo.get_by!(Department, organization_id: org_id, name: name)
    assert has_element?(team, "#invitation_department_id option[value='#{department.id}']", name)
    department
  end

  defp create_role(team, name, org_id, permissions \\ []) do
    team |> form("#role-form", role: %{name: name, permissions: permissions}) |> render_submit()
    role = Repo.get_by!(Role, organization_id: org_id, name: name)
    assert has_element?(team, "#organization-role-#{role.key}")
    role
  end

  defp grant(team, department, email, role) do
    user = Repo.get_by!(User, email: email)

    member =
      Repo.get_by!(Membership, user_id: user.id, organization_id: department.organization_id)

    team
    |> form("#grant-form-#{member.id}", grant: %{department_id: department.id, role: role.key})
    |> render_submit()

    assert has_element?(team, "#permissions-#{member.id} .member-grant", role.name)
  end

  defp invite(team, department, name, email) do
    team
    |> form("#invite-form",
      invitation: %{department_id: department.id, role: "staff", email: email}
    )
    |> render_submit()

    code =
      team
      |> element("#invitation-code")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.text()
      |> String.trim()

    accept_and_login(code, name, email)
  end

  defp accept_and_login(code, name, email) do
    accepted =
      post(build_conn(), ~p"/convite", account: %{code: code, name: name, password: @password})

    assert redirected_to(accepted) == "/entrar"
    post(build_conn(), ~p"/entrar", login: %{email: email, password: @password}) |> recycle()
  end
end
