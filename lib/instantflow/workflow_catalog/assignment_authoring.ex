defmodule Instantflow.WorkflowCatalog.AssignmentAuthoring do
  @moduledoc "Authoring for named section assignments and access limited to the assignee."
  alias Instantflow.WorkflowCatalog.Definition

  def types do
    %{
      assignment_enabled: :boolean,
      assignee_role: :string,
      assignee_department: :string,
      assignment_managers: {:array, :string},
      assignment_stages: {:array, :string},
      assignee_only: :boolean,
      assignee_edit_stages: {:array, :string}
    }
  end

  def form(item) do
    assignment = item["assignment"]
    private_access = private_assignee_access(item)

    %{
      assignment_enabled: assignment != nil,
      assignee_role: assignment["role"],
      assignee_department: assignment["department_binding"],
      assignment_stages: assignment["stages"] || [],
      assignment_managers:
        for(actor <- assignment["managers"] || [], key = manager_key(actor), do: key),
      assignee_only: private_access != nil,
      assignee_edit_stages: (private_access && private_access["edit_stages"]) || []
    }
  end

  def section_options(definition) do
    for section <- definition["sections"],
        section["assignment"],
        do: {section["label"], section["key"]}
  end

  def assignee_role(definition, key) do
    section = Enum.find(definition["sections"] || [], &(&1["key"] == key))
    get_in(section, ["assignment", "role"])
  end

  def custom_managers?(section) do
    Enum.any?(get_in(section, ["assignment", "managers"]) || [], &is_nil(manager_key(&1)))
  end

  def apply_to(section, v, old_assignment) do
    if v.assignment_enabled do
      assignment = %{
        "role" => v.assignee_role,
        "department_binding" => v.assignee_department,
        "stages" => v.assignment_stages,
        "managers" => assignment_managers(old_assignment, v.assignment_managers)
      }

      section = Map.put(section, "assignment", assignment)

      if v.assignee_only do
        %{
          section
          | "classification" => "restricted",
            "access" => [
              %{
                "role" => v.assignee_role,
                "scope" => "assigned_user",
                "assignment_key" => v.key,
                "read" => true,
                "edit_stages" => v.assignee_edit_stages
              }
            ]
        }
      else
        section
      end
    else
      section
    end
  end

  def validate(old, %{"assignment" => spec} = section, d) do
    roles = Enum.map(d["role_requirements"], & &1["key"])
    stages = Enum.map(d["stages"], & &1["key"])

    assignee = %{
      "scope" => "workflow_department",
      "role" => spec["role"],
      "department_binding" => spec["department_binding"]
    }

    private_access = private_assignee_access(section)

    cond do
      spec != old["assignment"] and not Definition.valid_actor?(assignee, roles, d) ->
        {:error,
         {:invalid_definition,
          ["Escolha um papel e um departamento do processo para a pessoa atribuída."]}}

      spec != old["assignment"] and
          (spec["managers"] == [] or
             not Enum.all?(spec["managers"], &Definition.valid_actor?(&1, roles, d))) ->
        {:error, {:invalid_definition, ["Selecione quem pode atribuir uma pessoa a esta seção."]}}

      spec != old["assignment"] and
          (spec["stages"] == [] or not Enum.all?(spec["stages"], &(&1 in stages))) ->
        {:error,
         {:invalid_definition, ["Selecione as etapas em que é possível fazer a atribuição."]}}

      private_access && private_access != private_assignee_access(old) &&
          not Enum.all?(private_access["edit_stages"], &(&1 in stages)) ->
        {:error,
         {:invalid_definition, ["Escolha etapas existentes para editar as notas privadas."]}}

      true ->
        :ok
    end
  end

  def validate(_, _, _), do: :ok

  defp private_assignee_access(%{
         "classification" => "restricted",
         "key" => key,
         "assignment" => %{"role" => role},
         "access" => [
           %{"scope" => "assigned_user", "role" => role, "assignment_key" => key, "read" => true} =
             access
         ]
       }),
       do: access

  defp private_assignee_access(_), do: nil

  defp manager_key(%{
         "scope" => "workflow_department",
         "role" => role,
         "department_binding" => dep
       }),
       do: "#{role}:#{dep}"

  defp manager_key(%{"scope" => "assigned_department", "role" => role}), do: "#{role}:"
  defp manager_key(_), do: nil

  defp assignment_managers(previous, keys) do
    # Keep unrepresented imported actors and stable order for untouched declarations.
    kept =
      Enum.filter(previous["managers"] || [], fn actor ->
        key = manager_key(actor)
        is_nil(key) or key in keys
      end)

    added =
      for key <- keys -- Enum.map(kept, &manager_key/1) do
        case String.split(key, ":", parts: 2) do
          [role, ""] ->
            %{"role" => role, "scope" => "assigned_department"}

          [role, department] ->
            %{
              "role" => role,
              "scope" => "workflow_department",
              "department_binding" => department
            }
        end
      end

    kept ++ added
  end
end
