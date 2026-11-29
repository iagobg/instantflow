defmodule InstantflowWeb.PublicationDiagnostics do
  @moduledoc "Resolves publication diagnostics against the draft's current editable controls."
  alias Instantflow.WorkflowCatalog.{Authoring, Workspaces}

  def for_error(error, definition) do
    path =
      error
      |> String.split(":", parts: 2)
      |> hd()
      |> String.replace_prefix("modelo.", "")
      |> String.replace(~r/\[(\d+)\]/, ".\\1")
      |> String.split(".")

    {id, selection} = resolve(path, definition)
    %{message: error, id: id, selection: selection, panel: panel(id, selection)}
  end

  defp panel(_, {:item, _, _, _}), do: "authoring-items"
  defp panel(_, {:page, _}), do: "workspace-configuration"
  defp panel("interface-" <> _, _), do: "workspace-configuration"
  defp panel("metadata_" <> _, _), do: "authoring-overview"
  defp panel("advanced_json", _), do: "advanced-template"
  defp panel(_, _), do: "authoring-people"

  defp resolve(["mapeamentos", group, key], d) do
    case {group, Enum.find(d["bindings"], &(&1["key"] == key))} do
      {"roles", _} ->
        if Enum.any?(d["role_requirements"], &(&1["key"] == key)),
          do: {"mapping-role-" <> key, nil},
          else: {"save-mappings", nil}

      {"departments", %{"type" => "department"}} ->
        {"mapping-department-" <> key, nil}

      {"budgets", %{"type" => "budget"}} ->
        {"mapping-budget-" <> key, nil}

      _ ->
        {"save-mappings", nil}
    end
  end

  defp resolve([field], _) when field in ~w(name description template_version),
    do: {"metadata_" <> field, nil}

  defp resolve(["interface", "pages", ref | attrs], d) do
    with %{} = page <- lookup(Workspaces.pages(d), ref),
         field when is_binary(field) <- page_field(attrs) do
      {"interface_page_" <> field, {:page, page["key"]}}
    else
      _ -> advanced()
    end
  end

  defp resolve(["interface", "access", field], _) when field == "view",
    do: {"interface-access-view", nil}

  defp resolve(["interface", "access", kind], d) when kind in ~w(configure operate),
    do: block_control(d, Workspaces.operational_blocks(), "interface-access-" <> kind)

  defp resolve(["interface", "lifecycle", "close_transition"], d),
    do: block_control(d, ["settlement"], "interface_page_close_transition")

  defp resolve(["interface", "operations", "payment_methods"], d),
    do: block_control(d, ["settlement"], "interface_page_payment_methods")

  defp resolve(["interface", "finance" | _], d),
    do: block_control(d, ~w(finance_setup finance_summary), "interface_page_finance_binding")

  defp resolve(["transitions", ref, "actors", index, field], d)
       when field in ~w(role department_binding) do
    edge = lookup(d["transitions"], ref)

    case edge && lookup(edge["actors"], index) do
      %{"scope" => "requester"} ->
        {"item_requester_roles", {:item, "transitions", nil, edge["key"]}}

      %{"scope" => "assigned_department"} ->
        {"item_department_roles", {:item, "transitions", nil, edge["key"]}}

      %{"scope" => "workflow_department"} ->
        {"item_fixed_department_actors", {:item, "transitions", nil, edge["key"]}}

      _ ->
        advanced()
    end
  end

  defp resolve(["sections", ref, children, index | attrs], d)
       when children in ~w(fields access) do
    with %{} = section <- lookup(d["sections"], ref) do
      item_target(children, section["key"], lookup(section[children], index), attrs)
    else
      _ -> advanced()
    end
  end

  defp resolve([collection, ref | attrs], d)
       when collection in ~w(stages transitions sections views communications participants) do
    item_target(collection, nil, lookup(d[collection], ref), attrs)
  end

  # Some declarations (for instance capabilities and calculation bindings) have
  # no dedicated visual editor. The JSON control is their actual editing surface.
  defp resolve(_, _), do: advanced()
  defp advanced, do: {"advanced_json", nil}

  defp block_control(d, blocks, id) do
    case Enum.find(Workspaces.pages(d), fn page -> Enum.any?(page["blocks"], &(&1 in blocks)) end) do
      nil -> advanced()
      page -> {id, {:page, page["key"]}}
    end
  end

  defp item_target(collection, parent, %{} = item, attrs) do
    case item_field(collection, attrs) do
      nil ->
        advanced()

      field ->
        {"item_" <> field, {:item, collection, parent, Authoring.identity(item, collection)}}
    end
  end

  defp item_target(_, _, _, _), do: advanced()

  defp item_field("sections", ["assignment", "role"]), do: "assignee_role"
  defp item_field("sections", ["assignment", "department_binding"]), do: "assignee_department"
  defp item_field("sections", ["assignment", "stages"]), do: "assignment_stages"
  defp item_field("sections", ["assignment", "managers" | _]), do: "assignment_managers"

  defp item_field("stages", [flag]) when flag in ~w(initial terminal), do: flag

  defp item_field("transitions", ["finance", field])
       when field in ~w(account_binding amount_field quantity_field received_field), do: field

  defp item_field("transitions", ["finance" | _]), do: "finance_operation"
  defp item_field("transitions", ["reset" | _]), do: "reset_sections"

  defp item_field("transitions", [field]) when field in ~w(from to kind required_fields),
    do: field

  defp item_field("access", [field])
       when field in ~w(role edit_stages scope relationship department_binding assignment_key),
       do: field

  defp item_field("fields", ["reference", "relationship"]), do: "reference_relationship"
  defp item_field("fields", ["reference", "target"]), do: "reference_target"

  # A dangling assignment or mixed policy opens in the existing-reviewers mode.
  # The scope selector is visible in every mode and lets the author repair it.
  defp item_field("fields", ["document_policy" | _]), do: "document_reviewer_scope"
  defp item_field("participants", ["candidate_roles"]), do: "candidate_roles"
  defp item_field("participants", ["managers", _, "department_binding"]), do: "department_binding"
  defp item_field("participants", ["managers" | _]), do: "manager_roles"
  defp item_field("communications", ["fields"]), do: "message_fields"
  defp item_field("communications", ["release_actors" | _]), do: "manager_roles"
  defp item_field("communications", ["recipient_relationship"]), do: "recipient_relationship"
  defp item_field("views", ["filters"]), do: "view_filters"
  defp item_field("views", ["urgency" | _]), do: "urgency_field"
  defp item_field("views", ["sort" | _]), do: "sort_field"

  defp item_field("views", [field])
       when field in ~w(visibility_roles calendar_field assignment_section columns), do: field

  defp item_field(_, _), do: nil

  defp page_field(["participant", "visibility_roles"]), do: "participant_visibility"

  defp page_field(["participant", field])
       when field in ~w(audience fields documents actions messages),
       do: "participant_" <> field

  defp page_field(["participant"]), do: "participant_enabled"
  defp page_field([field]) when field in ~w(blocks key label), do: field
  defp page_field(_), do: nil

  defp lookup(items, ref) when is_list(items) do
    case Integer.parse(ref) do
      {index, ""} when index >= 0 -> Enum.at(items, index)
      _ -> Enum.find(items, &(&1["key"] == ref))
    end
  end

  defp lookup(_, _), do: nil
end
