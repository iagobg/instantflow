defmodule Instantflow.Access do
  @moduledoc "Local grants bind a role to a department; administration grants no implicit record access."
  import Ecto.Query
  alias Instantflow.{Repo, Tenant}
  alias Instantflow.Access.{Grant, Role}
  alias Instantflow.Identity.{Department, Membership}

  @membership_roles ~w(admin staff parent external)
  def membership_roles, do: @membership_roles

  def roles_topic(actor), do: "organization:#{actor.organization_id}:roles"

  def list_roles(actor) do
    Tenant.read(
      actor,
      fn scope ->
        if scope.role == "admin" do
          Repo.all(
            from r in Role,
              where: r.organization_id == ^scope.organization_id,
              order_by: [r.name, r.key]
          )
        else
          []
        end
      end,
      []
    )
  end

  @doc "Resolve submitted role identities inside the caller's tenant transaction."
  def binding_keys(org, keys) when is_integer(org) and length(keys) >= 0 do
    keys = keys |> Enum.filter(&is_binary/1) |> Enum.uniq()
    candidates = keys -- @membership_roles

    known =
      if candidates == [],
        do: [],
        else:
          Repo.all(
            from r in Role,
              where: r.organization_id == ^org and r.key in ^candidates,
              select: r.key
          )

    allowed = MapSet.new(@membership_roles ++ known)
    Enum.filter(keys, &MapSet.member?(allowed, &1))
  end

  def binding_keys(_, _), do: []

  def valid_binding_roles?(org, keys) when length(keys) > 0 do
    MapSet.new(binding_keys(org, keys)) == MapSet.new(keys)
  end

  def valid_binding_roles?(_, _), do: false

  def create_role(actor, attrs) do
    change_role(actor, "role_created", fn scope ->
      %Role{organization_id: scope.organization_id, key: "local_" <> Ecto.UUID.generate()}
      |> Role.changeset(attrs)
      |> Repo.insert()
    end)
  end

  def update_role(actor, key, attrs) do
    change_role(actor, "role_updated", fn scope ->
      role = is_binary(key) && Repo.get_by(Role, key: key, organization_id: scope.organization_id)
      unless role, do: Repo.rollback(:forbidden)

      expected = Map.get(attrs, "revision", Map.get(attrs, :revision))

      unless expected in [role.revision, Integer.to_string(role.revision)],
        do: Repo.rollback(:conflict)

      role
      |> Role.changeset(attrs)
      |> Ecto.Changeset.change(revision: role.revision + 1)
      |> Repo.update()
    end)
  end

  defp change_role(actor, operation, fun) do
    result =
      Tenant.authorize_change(actor, fn scope ->
        unless scope.role == "admin", do: Repo.rollback(:forbidden)

        case fun.(scope) do
          {:ok, role} ->
            Repo.insert!(%Instantflow.Organizations.Event{
              organization_id: scope.organization_id,
              actor_id: scope.user_id,
              operation: operation,
              key: "role:#{role.key}:revision:#{role.revision}"
            })

            role

          {:error, changeset} ->
            Repo.rollback(changeset)
        end
      end)

    if match?({:ok, _}, result) do
      Phoenix.PubSub.broadcast(Instantflow.PubSub, roles_topic(actor), :roles_changed)

      if operation == "role_updated" do
        Phoenix.PubSub.broadcast(
          Instantflow.PubSub,
          "organization:#{actor.organization_id}",
          :permissions_changed
        )
      end
    end

    result
  end

  defp grants_with_permissions do
    from g in Grant,
      join: r in Role,
      on: r.organization_id == g.organization_id and r.key == g.role,
      select_merge: %{permissions: r.permissions}
  end

  def load(%Membership{} = actor) do
    grants =
      Repo.all(
        from g in grants_with_permissions(),
          where: g.membership_id == ^actor.id and g.organization_id == ^actor.organization_id
      )

    %{actor | grants: grants}
  end

  @doc "Load grants for a bounded batch of current memberships inside the tenant authorization gate."
  def load_many([]), do: []

  def load_many(members) do
    unless Repo.in_transaction?(),
      do: raise(ArgumentError, "Grant batches require a tenant authorization transaction")

    ids = Enum.map(members, & &1.id)

    grants =
      Repo.all(from g in grants_with_permissions(), where: g.membership_id in ^ids)
      |> Enum.group_by(&{&1.organization_id, &1.membership_id})

    Enum.map(members, fn member ->
      %{member | grants: Map.get(grants, {member.organization_id, member.id}, [])}
    end)
  end

  def profiles(actor),
    do: [%{role: actor.role, department_id: actor.department_id} | actor.grants]

  @doc "A projection freshness signal, never proof of authority. Compare only freshly loaded scopes."
  def fingerprint(actor) do
    {actor.organization_id, actor.user_id, actor.id, actor.role, actor.department_id,
     actor.grants
     |> Enum.map(&{&1.department_id, &1.role, &1.permissions})
     |> Enum.uniq()
     |> Enum.sort()}
  end

  def role?(actor, roles), do: Enum.any?(profiles(actor), &(&1.role in roles))
  def department?(actor, id), do: Enum.any?(profiles(actor), &(&1.department_id == id))

  def permitted?(actor, permission, department_id \\ nil) do
    Enum.any?(actor.grants, fn grant ->
      permission in grant.permissions and
        (is_nil(department_id) or grant.department_id == department_id)
    end)
  end

  def grant(actor, member_id, department_id, role) do
    change(actor, fn a ->
      member =
        Repo.get_by(Membership, id: member_id, organization_id: a.organization_id, active: true)

      department = Repo.get_by(Department, id: department_id, organization_id: a.organization_id)

      unless member && department && is_binary(role) &&
               Repo.exists?(
                 from r in Role, where: r.organization_id == ^a.organization_id and r.key == ^role
               ),
             do: Repo.rollback(:forbidden)

      grant =
        Repo.get_by(Grant,
          organization_id: a.organization_id,
          membership_id: member.id,
          department_id: department.id,
          role: role
        ) ||
          Repo.insert!(%Grant{
            organization_id: a.organization_id,
            membership_id: member.id,
            department_id: department.id,
            role: role
          })

      audit(a, "grant_added", grant)
      {member, grant}
    end)
  end

  def revoke(actor, id) do
    change(actor, fn a ->
      grant = Repo.get_by(Grant, id: id, organization_id: a.organization_id)
      unless grant, do: Repo.rollback(:forbidden)
      member = Repo.get!(Membership, grant.membership_id)
      Repo.delete!(grant)
      audit(a, "grant_revoked", grant)
      {member, grant}
    end)
  end

  defp change(actor, fun) do
    result =
      Tenant.authorize_change(actor, fn a ->
        unless a.role == "admin", do: Repo.rollback(:forbidden)
        fun.(a)
      end)

    case result do
      {:ok, {member, _}} ->
        Phoenix.PubSub.broadcast(
          Instantflow.PubSub,
          "organization:#{member.organization_id}:user:#{member.user_id}",
          :permissions_changed
        )

      _ ->
        :ok
    end

    result
  end

  defp audit(a, operation, grant) do
    Repo.insert!(%Instantflow.Organizations.Event{
      organization_id: a.organization_id,
      actor_id: a.user_id,
      operation: operation,
      key:
        "#{operation}:member:#{grant.membership_id}:department:#{grant.department_id}:role:#{grant.role}:#{Ecto.UUID.generate()}"
    })
  end
end
