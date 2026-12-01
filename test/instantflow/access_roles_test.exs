defmodule Instantflow.AccessRolesTest do
  use Instantflow.DataCase, async: true
  import Instantflow.IdentityFixtures
  alias Instantflow.{Access, Finance, Identity, Tenant, WorkflowCatalog}
  alias Instantflow.Access.Role
  alias Instantflow.Identity.{Department, Membership, Organization}
  alias Instantflow.WorkflowCatalog.Templates

  test "a local role can reproduce a school finance function and lose it on existing grants" do
    admin = staff_fixture()
    editor = staff_fixture("staff")
    school_allocator = staff_fixture("staff")
    department = editor.department_id

    {:ok, other_department} = Identity.create_department(admin, %{"name" => "Comercial"})
    {:ok, account} = Finance.create_account(admin, department, "Produção")
    {:ok, other_account} = Finance.create_account(admin, other_department.id, "Vendas")
    {:ok, _} = Access.grant(admin, school_allocator.id, department, "finance_allocator")

    assert {:ok, role} =
             Access.create_role(admin, %{
               "name" => "Produção editorial",
               "permissions" => ["finance_view", "finance_allocator"]
             })

    assert {:ok, _} = Access.grant(admin, editor.id, department, role.key)
    loaded = Identity.scope(editor.user_id, editor.organization_id)
    assert Access.role?(loaded, [role.key])
    refute Access.role?(loaded, ["finance_allocator"])

    assert {:ok, _} = Finance.allocate(school_allocator, account.id, 100, "Reserva", "base")
    assert {:ok, _} = Finance.allocate(loaded, account.id, 200, "Produção", "custom")
    assert {:error, :forbidden} = Finance.allocate(loaded, other_account.id, 5, "Venda", "other")

    assert {:ok, renamed} =
             Access.update_role(admin, role.key, %{
               "name" => "Leitura de orçamento",
               "revision" => role.revision,
               "permissions" => ["finance_view"]
             })

    assert renamed.key == role.key

    assert {:error, :forbidden} =
             Finance.allocate(loaded, account.id, 5, "Produção", "after-edit")

    assert [%{allocated: 300}] = Finance.accounts(loaded)
    assert {:ok, _} = Finance.allocate(school_allocator, account.id, 1, "Reserva", "base-still")

    assert {:error, _} =
             Access.update_role(admin, role.key, %{
               "revision" => role.revision,
               "permissions" => ["finance_allocator"]
             })

    assert {:error, :forbidden} = Finance.allocate(loaded, account.id, 1, "Produção", "stale")
  end

  test "only the current local administrator can create roles and reserved account access cannot be granted" do
    admin = staff_fixture()
    staff = staff_fixture("staff")

    assert {:error, :forbidden} =
             Access.create_role(%{staff | role: "admin"}, %{"name" => "Revisor"})

    assert {:error, %Ecto.Changeset{}} =
             Access.create_role(admin, %{
               "name" => "Diretoria editorial",
               "permissions" => ["admin"]
             })

    for type <- ~w(admin staff parent external) do
      assert {:error, :forbidden} = Access.grant(admin, staff.id, staff.department_id, type)
    end

    assert {:ok, role} = Access.create_role(admin, %{"name" => "Revisor"})
    assert {:error, %Ecto.Changeset{}} = Access.create_role(admin, %{"name" => "  REVISOR  "})

    Repo.update!(Ecto.Changeset.change(Repo.get!(Membership, admin.id), role: "staff"))

    assert {:error, :forbidden} =
             Access.update_role(admin, role.key, %{
               "revision" => role.revision,
               "permissions" => ["finance_allocator"]
             })
  end

  test "role grants, workflow bindings and role management resolve in the current organization" do
    admin = staff_fixture()
    staff = staff_fixture("staff")
    other = Repo.insert!(%Organization{slug: "sello", name: "Sello"})
    department = Repo.insert!(%Department{organization_id: other.id, name: "Redação"})

    Repo.insert!(%Membership{
      user_id: admin.user_id,
      organization_id: other.id,
      department_id: department.id,
      role: "admin"
    })

    sello = Identity.scope(admin.user_id, other.id)
    assert {:ok, role} = Access.create_role(sello, %{"name" => "Revisor de roteiro"})
    refute Enum.any?(Access.list_roles(admin), &(&1.name == role.name))

    assert {:ok, nil} =
             Tenant.raw(admin.organization_id, fn -> Repo.get_by(Role, key: role.key) end)

    assert {:error, :forbidden} = Access.grant(admin, staff.id, staff.department_id, role.key)

    mappings = %{
      "roles" => %{"requester" => ["staff"], "reviewer" => [role.key]},
      "departments" => %{"responsible" => staff.department_id}
    }

    definition = Templates.starter("review", "Revisão")
    assert {:error, :invalid_bindings} = WorkflowCatalog.publish(admin, definition, mappings)

    assert {:error, _} =
             Access.update_role(admin, role.key, %{
               "revision" => role.revision,
               "name" => "Alheio"
             })

    assert {:ok, local} = Access.create_role(admin, %{"name" => role.name})
    assert {:ok, _} = Access.grant(admin, staff.id, staff.department_id, local.key)

    assert {:ok, _} =
             WorkflowCatalog.publish(
               admin,
               definition,
               put_in(mappings["roles"]["reviewer"], [local.key])
             )

    assert Enum.any?(Access.list_roles(sello), &(&1.key == role.key and &1.name == role.name))
  end
end
