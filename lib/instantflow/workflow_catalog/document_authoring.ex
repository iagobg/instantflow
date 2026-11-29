defmodule Instantflow.WorkflowCatalog.DocumentAuthoring do
  @moduledoc "Authoring for private attachment review, supported media and upload limits."
  alias Instantflow.WorkflowCatalog.AssignmentAuthoring

  def types do
    %{
      document_reviewer_scope: :string,
      document_assignment_key: :string,
      document_reviewers: {:array, :string},
      document_department: :string,
      document_max_bytes: :integer,
      document_media_types: {:array, :string}
    }
  end

  def form(item, definition) do
    reviewers = get_in(item, ["document_policy", "reviewers"]) || []

    %{
      document_reviewer_scope: document_reviewer_scope(reviewers, definition),
      document_assignment_key: get_in(reviewers, [Access.at(0), "assignment_key"]),
      document_reviewers: for(a <- reviewers, a["scope"] == "workflow_department", do: a["role"]),
      document_department:
        get_in(item, ["document_policy", "reviewers", Access.at(0), "department_binding"]),
      document_max_bytes: get_in(item, ["document_policy", "max_bytes"]) || 5_242_880,
      document_media_types:
        get_in(item, ["document_policy", "media_types"]) ||
          ~w(application/pdf image/png image/jpeg)
    }
  end

  def apply_to(field, v, old, definition) do
    case document_actors(v, old, definition) do
      [] ->
        field

      reviewers ->
        Map.put(field, "document_policy", %{
          "reviewers" => reviewers,
          "max_bytes" => v.document_max_bytes,
          "media_types" => v.document_media_types
        })
    end
  end

  defp document_reviewer_scope([], _definition), do: "workflow_department"

  defp document_reviewer_scope(
         [%{"scope" => "assigned_user", "role" => role, "assignment_key" => key}],
         definition
       ) do
    if AssignmentAuthoring.assignee_role(definition, key) == role,
      do: "assigned_user",
      else: "custom"
  end

  defp document_reviewer_scope(reviewers, _definition) do
    case Enum.uniq_by(reviewers, &{&1["scope"], &1["department_binding"]}) do
      [%{"scope" => "workflow_department"}] -> "workflow_department"
      _ -> "custom"
    end
  end

  defp document_actors(%{document_reviewer_scope: "custom"}, old, _) do
    old["document_policy"]["reviewers"] || raise ArgumentError
  end

  defp document_actors(
         %{document_reviewer_scope: "assigned_user", document_assignment_key: key},
         _,
         definition
       ) do
    role = AssignmentAuthoring.assignee_role(definition, key) || raise ArgumentError
    [%{"scope" => "assigned_user", "role" => role, "assignment_key" => key}]
  end

  defp document_actors(%{document_reviewer_scope: "workflow_department"} = values, _, _) do
    for role <- values.document_reviewers do
      %{
        "scope" => "workflow_department",
        "role" => role,
        "department_binding" => values.document_department
      }
    end
  end
end
