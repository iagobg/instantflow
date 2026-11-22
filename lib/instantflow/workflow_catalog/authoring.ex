defmodule Instantflow.WorkflowCatalog.Authoring do
  @moduledoc "Fixed, typed authoring controls over the declarative contract. No dynamic atoms or executable code."
  alias Instantflow.WorkflowCatalog.{Definition, Interchange}

  @collections ~w(stages sections fields access transitions actions roles bindings views participants communications)
  @types %{
    key: :string,
    label: :string,
    type: :string,
    initial: :boolean,
    terminal: :boolean,
    classification: :string,
    role: :string,
    scope: :string,
    department_binding: :string,
    assignment_key: :string,
    assignment_enabled: :boolean,
    assignee_role: :string,
    assignee_department: :string,
    assignment_managers: {:array, :string},
    assignment_stages: {:array, :string},
    assignee_only: :boolean,
    assignee_edit_stages: {:array, :string},
    relationship: :string,
    recipient_relationship: :string,
    message_fields: {:array, :string},
    guard_communication: :string,
    manager_roles: {:array, :string},
    candidate_roles: {:array, :string},
    reference_target: :string,
    reference_relationship: :string,
    document_reviewer_scope: :string,
    document_assignment_key: :string,
    document_reviewers: {:array, :string},
    document_department: :string,
    document_max_bytes: :integer,
    document_media_types: {:array, :string},
    read: :boolean,
    edit_stages: {:array, :string},
    options: :string,
    currency: :string,
    from: :string,
    to: :string,
    kind: :string,
    requester_roles: {:array, :string},
    department_roles: {:array, :string},
    fixed_department_actors: {:array, :string},
    finance_operation: :string,
    account_binding: :string,
    amount_field: :string,
    quantity_field: :string,
    received_field: :string,
    required_fields: {:array, :string},
    require_reason: :boolean,
    disallow_requester: :boolean,
    finance_sensitive: :boolean,
    history_visibility: :string,
    behavior: :string,
    columns: {:array, :string},
    visibility_roles: {:array, :string},
    view_filters: {:array, :string},
    sort_field: :string,
    sort_direction: :string,
    calendar_field: :string,
    urgency_field: :string,
    urgency_values: :string,
    assignment_section: :string,
    reset_sections: {:array, :string},
    invalidate_approvals: {:array, :string},
    reset_enabled: :boolean,
    creates: :boolean,
    guard_op: :string,
    guard_positive_fields: {:array, :string},
    guard_field: :string,
    guard_value: :string,
    guard_kind: :string,
    guard_json: :string
  }

  def collections, do: @collections

  def field_types,
    do:
      ~w(short_text long_text integer money date datetime boolean single_choice multiple_choice directory_reference attachment)

  def form(item \\ %{}, definition \\ nil) do
    positive_fields = positive_guard_fields(item["guard"], definition)
    assignment = item["assignment"]
    private_access = private_assignee_access(item)
    reviewers = get_in(item, ["document_policy", "reviewers"]) || []

    data = %{
      key: item["key"],
      label: item["label"],
      type: item["type"],
      initial: item["initial"] || false,
      terminal: item["terminal"] || false,
      classification: item["classification"] || "internal",
      role: item["role"],
      scope: item["scope"] || "requester",
      department_binding:
        item["department_binding"] ||
          get_in(item, ["managers", Access.at(0), "department_binding"]) ||
          get_in(item, ["release_actors", Access.at(0), "department_binding"]),
      assignment_key: item["assignment_key"],
      assignment_enabled: assignment != nil,
      assignee_role: assignment["role"],
      assignee_department: assignment["department_binding"],
      assignment_stages: assignment["stages"] || [],
      assignment_managers:
        for(actor <- assignment["managers"] || [], key = manager_key(actor), do: key),
      assignee_only: private_access != nil,
      assignee_edit_stages: (private_access && private_access["edit_stages"]) || [],
      relationship: item["relationship"],
      recipient_relationship: item["recipient_relationship"],
      message_fields: Enum.filter(item["fields"] || [], &is_binary/1),
      guard_communication: get_in(item, ["guard", "communication"]),
      manager_roles: for(a <- item["managers"] || item["release_actors"] || [], do: a["role"]),
      candidate_roles: item["candidate_roles"] || [],
      reference_target: get_in(item, ["reference", "target"]),
      reference_relationship: get_in(item, ["reference", "relationship"]),
      document_reviewer_scope: document_reviewer_scope(reviewers, definition),
      document_assignment_key: get_in(reviewers, [Access.at(0), "assignment_key"]),
      document_reviewers: for(a <- reviewers, a["scope"] == "workflow_department", do: a["role"]),
      document_department:
        get_in(item, ["document_policy", "reviewers", Access.at(0), "department_binding"]),
      document_max_bytes: get_in(item, ["document_policy", "max_bytes"]) || 5_242_880,
      document_media_types:
        get_in(item, ["document_policy", "media_types"]) ||
          ~w(application/pdf image/png image/jpeg),
      read: Map.get(item, "read", true),
      edit_stages: item["edit_stages"] || [],
      options: Enum.join(item["options"] || [], "\n"),
      currency: item["currency"] || "BRL",
      from: item["from"],
      to: item["to"],
      kind: item["kind"] || "forward",
      requester_roles: for(a <- item["actors"] || [], a["scope"] == "requester", do: a["role"]),
      department_roles:
        for(a <- item["actors"] || [], a["scope"] == "assigned_department", do: a["role"]),
      fixed_department_actors:
        for(
          a <- item["actors"] || [],
          a["scope"] == "workflow_department",
          do: "#{a["role"]}:#{a["department_binding"]}"
        ),
      finance_operation: get_in(item, ["finance", "operation"]),
      account_binding: get_in(item, ["finance", "account_binding"]),
      amount_field: get_in(item, ["finance", "amount_field"]),
      quantity_field: get_in(item, ["finance", "quantity_field"]),
      received_field: get_in(item, ["finance", "received_field"]),
      required_fields: item["required_fields"] || [],
      require_reason: item["require_reason"] || false,
      disallow_requester: item["disallow_requester"] || false,
      finance_sensitive: item["finance_sensitive"] || false,
      history_visibility: item["history_visibility"] || "participants",
      behavior: item["behavior"] || "success",
      columns: item["columns"] || [],
      visibility_roles: item["visibility_roles"] || [],
      view_filters: item["filters"] || [],
      sort_field: get_in(item, ["sort", "field"]) || "id",
      sort_direction: get_in(item, ["sort", "direction"]) || "desc",
      calendar_field: item["calendar_field"] || "",
      urgency_field: get_in(item, ["urgency", "field"]) || "",
      urgency_values: Enum.join(get_in(item, ["urgency", "values"]) || [], "\n"),
      assignment_section: item["assignment_section"] || "",
      reset_sections: get_in(item, ["reset", "sections"]) || [],
      invalidate_approvals: get_in(item, ["reset", "invalidate_approvals"]) || [],
      reset_enabled: Map.has_key?(item, "reset"),
      creates: definition != nil and item["key"] in definition["creation"]["roles"],
      guard_op: if(positive_fields == [], do: item["guard"]["op"] || "", else: "positive_fields"),
      guard_positive_fields: positive_fields,
      guard_field: item["guard"]["field"],
      guard_value:
        if(item["guard"] && Map.has_key?(item["guard"], "value"),
          do: Jason.encode!(item["guard"]["value"]),
          else: ""
        ),
      guard_kind: item["guard"]["kind"],
      guard_json: Interchange.encode(item["guard"])
    }

    Ecto.Changeset.change({data, @types})
  end

  def change(definition, collection, parent, original_key, params)
      when collection in @collections do
    params =
      Map.new(params, fn {key, value} ->
        {key, if(is_list(value), do: Enum.reject(value, &(&1 == "")), else: value)}
      end)

    current = items(definition, collection, parent)
    old = Enum.find(current, &(identity(&1, collection) == original_key)) || %{}
    # Editing metadata must preserve policies omitted by older or partial forms.
    source =
      if collection in ~w(transitions bindings fields sections),
        do: form(old, definition),
        else: form()

    changeset = Ecto.Changeset.cast(source, params, Map.keys(@types))

    if changeset.valid? do
      values = Ecto.Changeset.apply_changes(changeset)
      item = build(collection, values, old, definition)
      identity = identity(item, collection)

      cond do
        original_key != nil and old == %{} ->
          {:error, :not_found}

        original_key != nil and identity != original_key and collection not in ~w(access actions) ->
          {:error, :immutable_key}

        identity != original_key and Enum.any?(current, &(identity(&1, collection) == identity)) ->
          {:error, :duplicate_key}

        true ->
          updated =
            if original_key,
              do:
                Enum.map(
                  current,
                  &if(identity(&1, collection) == original_key, do: item, else: &1)
                ),
              else: current ++ [item]

          result = put_items(definition, collection, parent, updated)

          result =
            if collection == "roles",
              do:
                put_in(
                  result,
                  ["creation", "roles"],
                  update_members(result["creation"]["roles"], item["key"], values.creates)
                ),
              else: result

          result =
            cond do
              collection == "bindings" and item["type"] == "budget" -> enable(result, "finance")
              collection == "transitions" and item["finance"] -> enable(result, "finance")
              collection == "fields" and item["document_policy"] -> enable(result, "documents")
              true -> result
            end

          with :ok <- validate_edit(collection, old, item, result), do: {:ok, result}
      end
    else
      {:error, changeset}
    end
  rescue
    _ -> {:error, :invalid_control}
  end

  def change(_, _, _, _, _), do: {:error, :invalid_control}

  defp enable(d, capability), do: Map.update!(d, "capabilities", &Enum.uniq(&1 ++ [capability]))

  defp validate_edit("transitions", old, item, d) do
    actors = item["actors"] -- (old["actors"] || [])
    roles = Enum.map(d["role_requirements"], & &1["key"])
    destination = item["department_binding"]

    cond do
      item["finance"] != old["finance"] and item["finance"]["operation"] == "complete" and
          item["finance"]["quantity_field"] == item["finance"]["received_field"] ->
        {:error,
         {:invalid_definition,
          ["Selecione campos diferentes para a quantidade solicitada e a recebida."]}}

      item["finance"] != old["finance"] and not Definition.valid_finance?(item["finance"], d) ->
        {:error,
         {:invalid_definition,
          ["Selecione um vínculo de orçamento e campos compatíveis com a operação financeira."]}}

      Enum.any?(actors, &(not Definition.valid_actor?(&1, roles, d))) ->
        {:error,
         {:invalid_definition, ["Selecione papéis e departamentos declarados no processo."]}}

      destination != old["department_binding"] and not is_nil(destination) and
          not Enum.any?(d["bindings"], &(&1["type"] == "department" and &1["key"] == destination)) ->
        {:error, {:invalid_definition, ["Selecione um vínculo de departamento para o destino."]}}

      true ->
        :ok
    end
  end

  defp validate_edit("sections", old, %{"assignment" => spec} = section, d) do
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

  defp validate_edit(_, _, _, _), do: :ok

  def move_stage(definition, key, direction) when direction in ["up", "down"] do
    stages = definition["stages"]
    index = Enum.find_index(stages, &(&1["key"] == key))
    target = if index, do: index + if(direction == "up", do: -1, else: 1)

    if index && target >= 0 && target < length(stages) do
      reordered =
        stages
        |> List.replace_at(index, Enum.at(stages, target))
        |> List.replace_at(target, Enum.at(stages, index))

      {:ok, Map.put(definition, "stages", reordered)}
    else
      {:error, :invalid_control}
    end
  end

  def move_stage(_, _, _), do: {:error, :invalid_control}

  def remove(definition, collection, parent, key) when collection in @collections do
    list = items(definition, collection, parent)

    if Enum.any?(list, &(identity(&1, collection) == key)),
      do:
        {:ok,
         put_items(
           definition,
           collection,
           parent,
           Enum.reject(list, &(identity(&1, collection) == key))
         )},
      else: {:error, :not_found}
  rescue
    _ -> {:error, :not_found}
  end

  def remove(_, _, _, _), do: {:error, :invalid_control}

  def items(d, "fields", parent), do: find_parent(d["sections"], parent)["fields"]
  def items(d, "access", parent), do: find_parent(d["sections"], parent)["access"]
  def items(d, "actions", parent), do: find_parent(d["transitions"], parent)["actions"]
  def items(d, "roles", _), do: d["role_requirements"]
  def items(d, "participants", _), do: Map.get(d, "participants", [])
  def items(d, "communications", _), do: Map.get(d, "communications", [])
  def items(d, c, _) when c in @collections, do: d[c]

  def identity(%{"scope" => "participant"} = item, "access"),
    do: item["role"] <> ":participant:" <> item["relationship"]

  def identity(item, "access"), do: item["role"] <> ":" <> item["scope"]
  def identity(item, "actions"), do: item["type"] <> ":" <> item["behavior"]
  def identity(item, _), do: item["key"]

  defp find_parent(list, key), do: Enum.find(list, &(&1["key"] == key)) || raise(ArgumentError)

  defp put_items(d, collection, parent, items) when collection in ~w(fields access actions) do
    outer = if collection == "actions", do: "transitions", else: "sections"

    Map.update!(d, outer, fn list ->
      Enum.map(list, &if(&1["key"] == parent, do: Map.put(&1, collection, items), else: &1))
    end)
  end

  defp put_items(d, "roles", _, items) do
    roles = MapSet.new(items, & &1["key"])

    d
    |> Map.put("role_requirements", items)
    |> update_in(["creation", "roles"], &Enum.filter(&1, fn role -> role in roles end))
  end

  defp put_items(d, "communications", _, items) do
    d
    |> Map.put("communications", items)
    |> Map.update!("capabilities", &Enum.uniq(&1 ++ ["participants", "communications"]))
  end

  defp put_items(d, "participants", _, []), do: Map.delete(d, "participants")

  defp put_items(d, "participants", _, items) do
    d
    |> Map.put("participants", items)
    |> Map.update!("capabilities", &Enum.uniq(&1 ++ ["participants"]))
  end

  defp put_items(d, collection, _, items), do: Map.put(d, collection, items)

  defp update_members(list, key, true), do: Enum.uniq(list ++ [key])
  defp update_members(list, key, false), do: List.delete(list, key)
  defp base(v), do: %{"key" => v.key, "label" => v.label}

  defp build("stages", v, _, _),
    do: Map.merge(base(v), %{"initial" => v.initial, "terminal" => v.terminal})

  defp build("roles", v, _, _), do: base(v)

  defp build("communications", v, old, _) do
    actors =
      if Enum.all?(old["release_actors"] || [], &(&1["scope"] == "workflow_department")) do
        Enum.map(
          v.manager_roles,
          &%{
            "role" => &1,
            "scope" => "workflow_department",
            "department_binding" => v.department_binding
          }
        )
      else
        old["release_actors"]
      end

    Map.merge(base(v), %{
      "recipient_relationship" => v.recipient_relationship,
      "fields" => v.message_fields,
      "release_actors" => actors,
      "behavior" => v.behavior
    })
  end

  defp build("participants", v, old, _) do
    managers =
      if Enum.all?(old["managers"] || [], &(&1["scope"] == "workflow_department")) do
        Enum.map(
          v.manager_roles,
          &%{
            "role" => &1,
            "scope" => "workflow_department",
            "department_binding" => v.department_binding
          }
        )
      else
        # Imported assigned-department managers retain their declared semantics.
        old["managers"]
      end

    Map.merge(base(v), %{
      "kind" => v.kind,
      "managers" => managers,
      "candidate_roles" => v.candidate_roles
    })
  end

  defp build("bindings", v, old, _) do
    type = v.type || old["type"] || "department"

    unless type in ~w(department budget) and (old == %{} or type == old["type"]),
      do: raise(ArgumentError)

    Map.put(base(v), "type", type)
  end

  defp build("sections", v, old, _) do
    access =
      old["access"] ||
        [%{"role" => "requester", "scope" => "requester", "read" => true, "edit_stages" => []}]

    section =
      Map.merge(base(v), %{
        "classification" => v.classification,
        "fields" => old["fields"] || [],
        "access" => access
      })

    if v.assignment_enabled do
      assignment = %{
        "role" => v.assignee_role,
        "department_binding" => v.assignee_department,
        "stages" => v.assignment_stages,
        "managers" => assignment_managers(old["assignment"], v.assignment_managers)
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

  defp build("fields", v, old, definition) do
    field = Map.put(base(v), "type", v.type)

    cond do
      v.type == "attachment" ->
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

      v.type == "directory_reference" and v.reference_target not in [nil, ""] ->
        Map.put(field, "reference", %{
          "target" => v.reference_target,
          "relationship" => v.reference_relationship,
          "cardinality" => "one"
        })

      v.type in ~w(single_choice multiple_choice) ->
        Map.put(field, "options", String.split(v.options || "", "\n", trim: true))

      v.type == "money" ->
        Map.put(field, "currency", v.currency)

      true ->
        field
    end
  end

  defp build("access", v, _, _) do
    item = %{
      "role" => v.role,
      "scope" => v.scope,
      "read" => v.read,
      "edit_stages" => v.edit_stages
    }

    case v.scope do
      "participant" -> Map.put(item, "relationship", v.relationship)
      "workflow_department" -> Map.put(item, "department_binding", v.department_binding)
      "assigned_user" -> Map.put(item, "assignment_key", v.assignment_key)
      _ -> item
    end
  end

  defp build("actions", v, _, _), do: %{"type" => v.type, "behavior" => v.behavior}

  defp build("views", v, _, _) do
    view =
      Map.merge(base(v), %{
        "type" => v.type,
        "columns" => v.columns,
        "filters" => v.view_filters,
        "sort" => %{"field" => v.sort_field, "direction" => v.sort_direction}
      })

    view =
      if v.visibility_roles == [],
        do: view,
        else: Map.put(view, "visibility_roles", v.visibility_roles)

    view =
      if v.calendar_field in [nil, ""],
        do: view,
        else: Map.put(view, "calendar_field", v.calendar_field)

    view =
      if v.assignment_section in [nil, ""],
        do: view,
        else: Map.put(view, "assignment_section", v.assignment_section)

    if v.urgency_field in [nil, ""],
      do: view,
      else:
        Map.put(view, "urgency", %{
          "field" => v.urgency_field,
          "values" => String.split(v.urgency_values || "", "\n", trim: true)
        })
  end

  defp build("transitions", v, old, d) do
    fixed =
      Enum.map(v.fixed_department_actors, fn value ->
        [role, department] = String.split(value, ":", parts: 2)
        %{"role" => role, "scope" => "workflow_department", "department_binding" => department}
      end)

    actors =
      Enum.map(v.requester_roles, &%{"role" => &1, "scope" => "requester"}) ++
        Enum.map(v.department_roles, &%{"role" => &1, "scope" => "assigned_department"}) ++
        fixed ++
        Enum.filter(
          old["actors"] || [],
          &(&1["scope"] in ~w(assigned_user participant))
        )

    item =
      Map.merge(base(v), %{
        "from" => v.from,
        "to" => v.to,
        "kind" => v.kind,
        "actors" => actors,
        "required_fields" => v.required_fields,
        "require_reason" => v.require_reason or v.finance_operation == "reverse",
        "disallow_requester" => v.disallow_requester,
        "finance_sensitive" => v.finance_sensitive or v.finance_operation in ~w(reserve reverse),
        "history_visibility" => v.history_visibility,
        "actions" => old["actions"] || [],
        "guard" => guard(v, d, old["guard"])
      })

    item = Map.merge(Map.take(old, ~w(calculation requires_calculation handoff)), item)
    item = put_finance(item, v, old["finance"])

    item =
      if v.reset_enabled,
        do:
          Map.put(item, "reset", %{
            "sections" => v.reset_sections,
            "invalidate_approvals" => v.invalidate_approvals
          }),
        else: item

    if v.department_binding in [nil, ""],
      do: item,
      else: Map.put(item, "department_binding", v.department_binding)
  end

  defp document_reviewer_scope([], _definition), do: "workflow_department"

  defp document_reviewer_scope(
         [%{"scope" => "assigned_user", "role" => role, "assignment_key" => key}],
         definition
       ) do
    if assigned_role(definition, key) == role, do: "assigned_user", else: "custom"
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
    role = assigned_role(definition, key) || raise ArgumentError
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

  defp assigned_role(definition, key) do
    section = Enum.find((definition || %{})["sections"] || [], &(&1["key"] == key))
    get_in(section, ["assignment", "role"])
  end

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

  defp put_finance(item, %{finance_operation: nil}, _), do: item

  defp put_finance(item, v, old) do
    effect = %{"operation" => v.finance_operation, "account_binding" => v.account_binding}

    fields =
      case v.finance_operation do
        op when op in ~w(reserve post) ->
          %{"amount_field" => v.amount_field}

        "complete" ->
          %{"quantity_field" => v.quantity_field, "received_field" => v.received_field}

        op when op in ~w(release reverse) ->
          %{}
      end

    # Imported effects can carry optional audit fields. Keep them while editing
    # the same operation, and discard them when changing the operation.
    previous = if old && old["operation"] == v.finance_operation, do: old, else: %{}
    Map.put(item, "finance", previous |> Map.merge(effect) |> Map.merge(fields))
  end

  def positive_field_options(definition) do
    for {ref, field} <- Enum.sort(Definition.fields(definition)),
        field["type"] in ~w(integer money),
        do: {field["label"] <> " · " <> ref, ref}
  end

  defp positive_guard_fields(%{"op" => "all", "args" => args} = guard, definition)
       when map_size(guard) == 2 and is_list(args) and not is_nil(definition) do
    refs =
      for %{"op" => "gt", "value" => 0, "field" => ref} = rule <- args,
          map_size(rule) == 3,
          do: ref

    if length(refs) == length(args) and positive_selection?(refs, definition), do: refs, else: []
  end

  defp positive_guard_fields(_, _), do: []

  defp positive_selection?(refs, definition) do
    fields = Definition.fields(definition)

    length(refs) in 1..20 and Enum.uniq(refs) == refs and
      Enum.all?(refs, &(get_in(fields, [&1, "type"]) in ~w(integer money)))
  end

  defp guard(%{guard_op: "positive_fields", guard_positive_fields: refs}, definition, previous) do
    unless positive_selection?(refs, definition), do: raise(ArgumentError)
    previous_refs = positive_guard_fields(previous, definition)
    # Keep the order of existing checks when a browser submits a multi-select in option order.
    ordered = Enum.filter(previous_refs, &(&1 in refs)) ++ (refs -- previous_refs)
    %{"op" => "all", "args" => Enum.map(ordered, &%{"op" => "gt", "field" => &1, "value" => 0})}
  end

  defp guard(values, definition, _previous), do: guard(values, definition)

  defp guard(%{guard_op: op}, _) when op in [nil, ""], do: nil

  defp guard(%{guard_op: op} = v, _) when op in ~w(all any) do
    case Interchange.decode(v.guard_json) do
      {:ok, %{"op" => ^op} = g} -> g
      _ -> raise ArgumentError
    end
  end

  defp guard(%{guard_op: "delivery_succeeded"} = v, _),
    do: %{"op" => "delivery_succeeded", "kind" => v.guard_kind}

  defp guard(%{guard_op: "communication_succeeded"} = v, _),
    do: %{"op" => "communication_succeeded", "communication" => v.guard_communication}

  defp guard(%{guard_op: op} = v, _) when op in ~w(present attachment_ready),
    do: %{"op" => op, "field" => v.guard_field}

  defp guard(v, d) do
    field = Definition.fields(d)[v.guard_field] || raise ArgumentError

    value =
      case Jason.decode(v.guard_value || "") do
        {:ok, value} ->
          value

        _ ->
          if field["type"] in ~w(short_text long_text single_choice date datetime),
            do: v.guard_value,
            else: raise(ArgumentError)
      end

    %{"op" => v.guard_op, "field" => v.guard_field, "value" => value}
  end
end
