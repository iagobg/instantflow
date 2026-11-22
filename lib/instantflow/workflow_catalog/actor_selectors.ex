defmodule Instantflow.WorkflowCatalog.ActorSelectors do
  @moduledoc """
  Symbolic role and department choices in the builder. Each editor specifies which
  actor scopes it can change. Published bindings map these keys to local roles and departments.
  """

  def options(definition) do
    roles = Enum.map(definition["role_requirements"], &{&1["label"], &1["key"]})

    departments =
      for %{"type" => "department"} = binding <- definition["bindings"],
          do: {binding["label"], binding["key"]}

    fixed =
      for {role_label, role} <- roles, {department_label, department} <- departments do
        {"#{role_label} · #{department_label}", value(role, department)}
      end

    assigned =
      for {label, role} <- roles do
        {"#{label} · Departamento atribuído ao registro", value(role, "")}
      end

    %{roles: roles, departments: departments, fixed: fixed, assigned: assigned}
  end

  def fixed_department(role, department) do
    %{"role" => role, "scope" => "workflow_department", "department_binding" => department}
  end

  def department_value(%{
        "scope" => "workflow_department",
        "role" => role,
        "department_binding" => department
      }),
      do: value(role, department)

  def department_value(%{"scope" => "assigned_department", "role" => role}), do: value(role, "")
  def department_value(_other_actor), do: nil

  defp value(role, department), do: role <> ":" <> department

  def department_actor!(value, scopes) do
    actor =
      case String.split(value, ":") do
        [role, ""] when role != "" -> %{"role" => role, "scope" => "assigned_department"}
        [role, department] when role != "" -> fixed_department(role, department)
        _ -> raise ArgumentError
      end

    if actor["scope"] in scopes, do: actor, else: raise(ArgumentError)
  end

  def replace_selected(previous, selected, editable_scopes) do
    # Preserve the ordering and authority of imported scopes the control cannot edit.
    kept = Enum.filter(previous, &(&1["scope"] not in editable_scopes or &1 in selected))
    kept ++ (Enum.uniq(selected) -- kept)
  end
end
