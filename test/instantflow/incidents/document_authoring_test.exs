defmodule Instantflow.Incidents.DocumentAuthoringTest do
  use ExUnit.Case, async: true

  alias Instantflow.WorkflowCatalog.{Authoring, Definition, Templates}

  setup do
    d = Templates.starter("ocorrencias", "Ocorrências", "incident")
    %{definition: d}
  end

  test "a new private document can use the counselor assigned on the ticket", %{definition: d} do
    params = %{
      "key" => "plan",
      "label" => "Plano individual",
      "type" => "attachment",
      "document_reviewer_scope" => "assigned_user",
      "document_assignment_key" => "support",
      "document_media_types" => ["application/pdf"],
      "document_max_bytes" => "4096"
    }

    {:ok, model} = Authoring.change(d, "fields", "support", nil, params)
    assert :ok = Definition.validate(model)
    policy = Definition.fields(model)["support.plan"]["document_policy"]

    assert policy == %{
             "reviewers" => [
               %{"role" => "counselor", "scope" => "assigned_user", "assignment_key" => "support"}
             ],
             "media_types" => ["application/pdf"],
             "max_bytes" => 4096
           }

    {:ok, renamed} =
      Authoring.change(model, "fields", "support", "plan", %{"label" => "Plano revisado"})

    assert Definition.fields(renamed)["support.plan"]["document_policy"] == policy

    for key <- ["discipline", "unknown"] do
      assert {:error, _} =
               Authoring.change(
                 d,
                 "fields",
                 "support",
                 nil,
                 Map.put(params, "document_assignment_key", key)
               )
    end
  end

  test "mixed and custom reviewer declarations retain all their original restrictions", %{
    definition: d
  } do
    assigned = %{"scope" => "assigned_user", "assignment_key" => "support", "role" => "counselor"}

    dean = %{
      "scope" => "workflow_department",
      "department_binding" => "dean_department",
      "role" => "dean"
    }

    for reviewers <- [
          [assigned, dean],
          [dean, %{dean | "department_binding" => "support_department"}],
          [%{assigned | "role" => "dean"}]
        ] do
      d =
        update_in(
          d,
          [
            "sections",
            Access.filter(&(&1["key"] == "support")),
            "fields",
            Access.filter(&(&1["key"] == "attachment")),
            "document_policy"
          ],
          &Map.put(&1, "reviewers", reviewers)
        )

      attachment = Definition.fields(d)["support.attachment"]
      form = Authoring.form(attachment, d)
      assert Ecto.Changeset.get_field(form, :document_reviewer_scope) == "custom"

      {:ok, edited} =
        Authoring.change(d, "fields", "support", "attachment", %{"document_max_bytes" => "1024"})

      policy = Definition.fields(edited)["support.attachment"]["document_policy"]
      assert policy["reviewers"] == reviewers
      assert policy["max_bytes"] == 1024
    end
  end
end
