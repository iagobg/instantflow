defmodule Instantflow.WorkflowCatalog.Authoring do
  @moduledoc "Fixed, typed authoring controls over the declarative contract. No dynamic atoms or executable code."
  alias Instantflow.WorkflowCatalog.{
    ActorSelectors,
    AssignmentAuthoring,
    BudgetAuthoring,
    Definition,
    DocumentAuthoring,
    GuardAuthoring,
    ViewAuthoring
  }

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
           relationship: :string,
           recipient_relationship: :string,
           message_fields: {:array, :string},
           manager_roles: {:array, :string},
           candidate_roles: {:array, :string},
           reference_target: :string,
           reference_relationship: :string,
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
           required_fields: {:array, :string},
           require_reason: :boolean,
           disallow_requester: :boolean,
           finance_sensitive: :boolean,
           history_visibility: :string,
           behavior: :string,
           reset_sections: {:array, :string},
           invalidate_approvals: {:array, :string},
           reset_enabled: :boolean,
           creates: :boolean
         }
         |> Map.merge(GuardAuthoring.types())
         |> Map.merge(AssignmentAuthoring.types())
         |> Map.merge(DocumentAuthoring.types())
         |> Map.merge(BudgetAuthoring.types())
         |> Map.merge(ViewAuthoring.types())

  def collections, do: @collections

  def field_types,
    do:
      ~w(short_text long_text integer money date datetime boolean single_choice multiple_choice directory_reference attachment)

  def form(item \\ %{}, definition \\ nil) do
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
      relationship: item["relationship"],
      recipient_relationship: item["recipient_relationship"],
      message_fields: Enum.filter(item["fields"] || [], &is_binary/1),
      manager_roles: for(a <- item["managers"] || item["release_actors"] || [], do: a["role"]),
      candidate_roles: item["candidate_roles"] || [],
      reference_target: get_in(item, ["reference", "target"]),
      reference_relationship: get_in(item, ["reference", "relationship"]),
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
          do: ActorSelectors.department_value(a)
        ),
      required_fields: item["required_fields"] || [],
      require_reason: item["require_reason"] || false,
      disallow_requester: item["disallow_requester"] || false,
      finance_sensitive: item["finance_sensitive"] || false,
      history_visibility: item["history_visibility"] || "participants",
      behavior: item["behavior"] || "success",
      reset_sections: get_in(item, ["reset", "sections"]) || [],
      invalidate_approvals: get_in(item, ["reset", "invalidate_approvals"]) || [],
      reset_enabled: Map.has_key?(item, "reset"),
      creates: definition != nil and item["key"] in definition["creation"]["roles"]
    }

    data =
      data
      |> Map.merge(GuardAuthoring.form(item["guard"], definition))
      |> Map.merge(AssignmentAuthoring.form(item))
      |> Map.merge(DocumentAuthoring.form(item, definition))
      |> Map.merge(BudgetAuthoring.form(item))
      |> Map.merge(ViewAuthoring.form(item))

    Ecto.Changeset.change({data, @types})
  end

  def change(definition, collection, parent, original_key, params) do
    with {:ok, result, _key} <- change_item(definition, collection, parent, original_key, params),
         do: {:ok, result}
  end

  def change_item(definition, collection, parent, original_key, params)
      when collection in @collections do
    params =
      Map.new(params, fn {key, value} ->
        {key, if(is_list(value), do: Enum.reject(value, &(&1 == "")), else: value)}
      end)

    current = items(definition, collection, parent)
    old = Enum.find(current, &(identity(&1, collection) == original_key)) || %{}
    # Editing metadata must preserve policies omitted by older or partial forms.
    source =
      if collection in ~w(transitions bindings fields sections views access),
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

          with :ok <- validate_edit(collection, old, item, result), do: {:ok, result, identity}
      end
    else
      {:error, changeset}
    end
  rescue
    _ -> {:error, :invalid_control}
  end

  def change_item(_, _, _, _, _), do: {:error, :invalid_control}

  defp enable(d, capability), do: Map.update!(d, "capabilities", &Enum.uniq(&1 ++ [capability]))

  defp validate_edit("transitions", old, item, d) do
    actors = item["actors"] -- (old["actors"] || [])
    roles = Enum.map(d["role_requirements"], & &1["key"])
    destination = item["department_binding"]

    with :ok <- BudgetAuthoring.validate(old["finance"], item["finance"], d) do
      cond do
        Enum.any?(actors, &(not Definition.valid_actor?(&1, roles, d))) ->
          {:error,
           {:invalid_definition, ["Selecione papéis e departamentos declarados no processo."]}}

        destination != old["department_binding"] and not is_nil(destination) and
            not Enum.any?(
              d["bindings"],
              &(&1["type"] == "department" and &1["key"] == destination)
            ) ->
          {:error,
           {:invalid_definition, ["Selecione um vínculo de departamento para o destino."]}}

        true ->
          :ok
      end
    end
  end

  defp validate_edit("access", old, item, definition) do
    actor_fields = ~w(role scope department_binding assignment_key relationship)
    roles = Enum.map(definition["role_requirements"], & &1["key"])

    if Map.take(old, actor_fields) == Map.take(item, actor_fields) or
         Definition.valid_actor?(item, roles, definition),
       do: :ok,
       else:
         {:error,
          {:invalid_definition,
           ["Selecione um papel e uma referência válidos para o escopo da permissão."]}}
  end

  defp validate_edit("sections", old, section, d),
    do: AssignmentAuthoring.validate(old, section, d)

  defp validate_edit("views", old, item, definition),
    do: ViewAuthoring.validate_calendar(old, item, definition)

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

    AssignmentAuthoring.apply_to(section, v, old["assignment"])
  end

  defp build("fields", v, old, definition) do
    field = Map.put(base(v), "type", v.type)

    cond do
      v.type == "attachment" ->
        DocumentAuthoring.apply_to(field, v, old, definition)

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
      "participant" ->
        Map.put(item, "relationship", v.relationship)

      "workflow_department" ->
        Map.merge(item, ActorSelectors.fixed_department(v.role, v.department_binding))

      "assigned_user" ->
        Map.put(item, "assignment_key", v.assignment_key)

      _ ->
        item
    end
  end

  defp build("actions", v, _, _), do: %{"type" => v.type, "behavior" => v.behavior}

  defp build("views", values, old, _), do: ViewAuthoring.build(values, old)

  defp build("transitions", v, old, d) do
    selected =
      Enum.map(v.requester_roles, &%{"role" => &1, "scope" => "requester"}) ++
        Enum.map(v.department_roles, &%{"role" => &1, "scope" => "assigned_department"}) ++
        Enum.map(
          v.fixed_department_actors,
          &ActorSelectors.department_actor!(&1, ["workflow_department"])
        )

    actors =
      ActorSelectors.replace_selected(
        old["actors"] || [],
        selected,
        ~w(requester assigned_department workflow_department)
      )

    item =
      Map.merge(base(v), %{
        "from" => v.from,
        "to" => v.to,
        "kind" => v.kind,
        "actors" => actors,
        "required_fields" => v.required_fields,
        "require_reason" => v.require_reason,
        "disallow_requester" => v.disallow_requester,
        "finance_sensitive" => v.finance_sensitive,
        "history_visibility" => v.history_visibility,
        "actions" => old["actions"] || [],
        "guard" => GuardAuthoring.build(v, d, old["guard"])
      })

    item = Map.merge(Map.take(old, ~w(calculation requires_calculation handoff)), item)
    item = BudgetAuthoring.apply_to(item, v, old["finance"])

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
end
