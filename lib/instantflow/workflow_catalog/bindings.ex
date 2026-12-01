defmodule Instantflow.WorkflowCatalog.Bindings do
  @moduledoc """
  Resolves local installation mappings inside an authorized tenant transaction.

  Published mappings are immutable snapshots. Memberships, grants, relationship
  verification and suspension remain live and must be checked by each command.
  This module checks local mappings and correction-role separation. It never grants access.
  """
  import Ecto.Query
  alias Instantflow.{Access, Repo}
  alias Instantflow.Identity.Department
  alias Instantflow.Finance.Account

  def valid?(definition, bindings, organization_id, mode \\ :complete),
    do: errors(definition, bindings, organization_id, mode) == []

  def errors(definition, bindings, organization_id, mode \\ :complete)

  def errors(d, %{"roles" => roles, "departments" => departments} = bindings, org, mode)
      when is_map(roles) and is_map(departments) and mode in [:complete, :partial] do
    budgets = Map.get(bindings, "budgets", %{})
    local_roles = bound_role_keys(roles, org)

    unknown =
      for key <- Map.keys(bindings),
          key not in ~w(roles departments budgets),
          do: "mapeamentos.#{key}: grupo desconhecido."

    unknown ++
      group_errors(roles, Enum.map(d["role_requirements"], & &1["key"]), mode, "roles", fn list ->
        is_list(list) and list != [] and Enum.uniq(list) == list and
          Enum.all?(list, &MapSet.member?(local_roles, &1))
      end) ++
      handoff_errors(d, roles, mode) ++
      group_errors(departments, keys(d, "department"), mode, "departments", fn id ->
        is_integer(id) and
          Repo.exists?(
            from dep in Department,
              where: dep.id == ^id and dep.organization_id == ^org
          )
      end) ++
      group_errors(budgets, keys(d, "budget"), mode, "budgets", fn id ->
        is_integer(id) and
          Repo.exists?(
            from account in Account,
              where: account.id == ^id and account.organization_id == ^org
          )
      end)
  end

  def errors(_, _, _, _), do: ["mapeamentos: informe os grupos roles e departments."]

  defp bound_role_keys(roles, org) when is_map(roles) do
    keys = for {_symbol, list} <- roles, is_list(list), key <- list, is_binary(key), do: key
    MapSet.new(Access.binding_keys(org, keys))
  end

  defp bound_role_keys(_, _), do: MapSet.new()

  defp handoff_errors(_, _, :partial), do: []

  defp handoff_errors(d, roles, :complete) do
    staff_roles = d["creation"]["roles"] ++ (get_in(d, ["interface", "access", "view"]) || [])

    for edge <- d["transitions"],
        handoff = edge["handoff"],
        back = Enum.find(d["transitions"], &(&1["key"] == handoff["resubmit"])),
        staff = staff_roles ++ Enum.map(edge["actors"], & &1["role"]),
        actor <- back["actors"],
        key = actor["role"],
        local <- List.wrap(roles[key]),
        Enum.any?(staff, &(local in List.wrap(roles[&1]))),
        uniq: true do
      "mapeamentos.roles.#{key}: selecione para a família um papel local diferente dos papéis de criação e da equipe."
    end
  end

  defp keys(d, type), do: for(b <- d["bindings"], b["type"] == type, do: b["key"])

  defp group_errors(values, requirements, mode, group, valid?) when is_map(values) do
    missing =
      if mode == :complete do
        for key <- requirements,
            not Map.has_key?(values, key),
            do: "mapeamentos.#{group}.#{key}: selecione um mapeamento local."
      else
        []
      end

    missing ++
      Enum.flat_map(values, fn {key, value} ->
        cond do
          key not in requirements ->
            ["mapeamentos.#{group}.#{key}: referência não declarada."]

          not valid?.(value) ->
            ["mapeamentos.#{group}.#{key}: seleção inválida ou indisponível nesta organização."]

          true ->
            []
        end
      end)
  end

  defp group_errors(_, _, _, group, _), do: ["mapeamentos.#{group}: informe um objeto."]
end
