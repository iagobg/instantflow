defmodule InstantflowWeb.TeamDepartmentsLiveTest do
  use InstantflowWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Instantflow.IdentityFixtures
  alias Instantflow.{Identity, OperatorRepo, Repo}
  alias Instantflow.Identity.{Department, Membership, Organization}
  alias Instantflow.WorkflowCatalog.Draft
  alias Instantflow.WorkflowRuntime.Ticket

  @password "fictional-password-123"

  test "a new organization can set up and complete a cross-department approval" do
    previous = OperatorRepo.put_dynamic_repo(Repo)

    provision =
      try do
        Instantflow.Organizations.Operator.provision(
          "test",
          "oficina",
          "Oficina",
          "admin@example.test",
          "bootstrap"
        )
      after
        OperatorRepo.put_dynamic_repo(previous)
      end

    assert {:ok, %{token: admin_code, organization: org}} = provision
    admin = accept_and_login(admin_code, "Administrador", "admin@example.test")
    {:ok, team, _} = live(admin, ~p"/o/oficina/equipe")
    {:ok, models, _} = live(admin, ~p"/o/oficina/modelos")

    models
    |> form("#new-workflow-form", workflow: %{key: "approval", name: "Aprovação interna"})
    |> render_submit()

    draft = Repo.one!(Draft)
    {:ok, editor, _} = live(admin, ~p"/o/oficina/modelos/#{draft.id}")

    projects = create_department(team, "Projetos", org.id)
    purchases = create_department(team, "Compras", org.id)

    assert has_element?(
             editor,
             "#mapping-department-responsible option[value='#{purchases.id}']",
             "Compras"
           )

    assert has_element?(team, "select[id^='grant-department-'] option[value='#{purchases.id}']")

    requester = invite(team, projects, "Solicitante", "requester@example.test")
    reviewer = invite(team, purchases, "Revisora", "reviewer@example.test")

    editor
    |> form("#template-mappings",
      mapping: %{
        roles: %{requester: ["staff"], reviewer: ["staff"]},
        departments: %{responsible: purchases.id},
        assignment: "responsible"
      }
    )
    |> render_submit()

    editor |> element("#publish-template") |> render_click()
    editor |> element("#confirm-publish-template") |> render_click()
    assert has_element?(editor, "#published-version")

    {:ok, queue, _} = live(requester, ~p"/o/oficina/solicitacoes")

    result =
      queue
      |> form("#new-request-form", request: %{workflow_id: draft.workflow_id})
      |> render_submit()

    {:ok, record, _} = follow_redirect(result, requester)

    record
    |> form("#section-form-request", section: %{summary: "Comprar material"})
    |> render_submit()

    ticket = Repo.one!(Ticket)
    assert ticket.assigned_department_id == purchases.id
    refute has_element?(record, "#review-complete")
    {:ok, review, _} = live(reviewer, ~p"/o/oficina/solicitacoes/#{ticket.id}")
    review |> element("#review-complete") |> render_click()
    review |> form("#transition-form") |> render_submit(%{"transition" => "complete"})
    assert Repo.get!(Ticket, ticket.id).stage == "closed"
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

  defp create_department(team, name, org_id) do
    team |> form("#department-form", department: %{name: name}) |> render_submit()
    department = Repo.get_by!(Department, organization_id: org_id, name: name)
    assert has_element?(team, "#invitation_department_id option[value='#{department.id}']", name)
    department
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
