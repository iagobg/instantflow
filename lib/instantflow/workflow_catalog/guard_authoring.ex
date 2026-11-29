defmodule Instantflow.WorkflowCatalog.GuardAuthoring do
  @moduledoc "Typed builder controls for declarative transition conditions."
  alias Instantflow.WorkflowCatalog.{Definition, Interchange}

  def types do
    %{
      guard_op: :string,
      guard_communication: :string,
      guard_positive_fields: {:array, :string},
      guard_field: :string,
      guard_value: :string,
      guard_boolean: :string,
      guard_kind: :string,
      guard_json: :string
    }
  end

  def form(guard, definition) do
    positive_fields = positive_guard_fields(guard, definition)

    op =
      cond do
        positive_fields != [] -> "positive_fields"
        boolean_equality?(guard, definition) -> "boolean_equals"
        true -> guard["op"] || ""
      end

    %{
      guard_op: op,
      guard_communication: guard["communication"],
      guard_positive_fields: positive_fields,
      guard_field: guard["field"],
      guard_value:
        if(guard && Map.has_key?(guard, "value"), do: Jason.encode!(guard["value"]), else: ""),
      guard_boolean: if(op == "boolean_equals", do: to_string(guard["value"]), else: "true"),
      guard_kind: guard["kind"],
      guard_json: Interchange.encode(guard)
    }
  end

  def field_options(definition, types) do
    for {ref, field} <- Enum.sort(Definition.fields(definition)),
        field["type"] in types,
        do: {field["label"] <> " · " <> ref, ref}
  end

  defp boolean_equality?(%{"op" => "eq", "field" => ref, "value" => value}, definition)
       when is_boolean(value) and not is_nil(definition),
       do: get_in(Definition.fields(definition), [ref, "type"]) == "boolean"

  defp boolean_equality?(_, _), do: false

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

  def build(%{guard_op: "positive_fields", guard_positive_fields: refs}, definition, previous) do
    unless positive_selection?(refs, definition), do: raise(ArgumentError)
    previous_refs = positive_guard_fields(previous, definition)
    # Keep the order of existing checks when a browser submits a multi-select in option order.
    ordered = Enum.filter(previous_refs, &(&1 in refs)) ++ (refs -- previous_refs)
    %{"op" => "all", "args" => Enum.map(ordered, &%{"op" => "gt", "field" => &1, "value" => 0})}
  end

  def build(%{guard_op: "boolean_equals"} = values, definition, _previous) do
    field = Definition.fields(definition)[values.guard_field]

    unless field["type"] == "boolean" and values.guard_boolean in ["true", "false"],
      do: raise(ArgumentError)

    %{"op" => "eq", "field" => values.guard_field, "value" => values.guard_boolean == "true"}
  end

  def build(%{guard_op: op}, _, _) when op in [nil, ""], do: nil

  def build(%{guard_op: op} = v, _, _) when op in ~w(all any) do
    case Interchange.decode(v.guard_json) do
      {:ok, %{"op" => ^op} = g} -> g
      _ -> raise ArgumentError
    end
  end

  def build(%{guard_op: "delivery_succeeded"} = v, _, _),
    do: %{"op" => "delivery_succeeded", "kind" => v.guard_kind}

  def build(%{guard_op: "communication_succeeded"} = v, _, _),
    do: %{"op" => "communication_succeeded", "communication" => v.guard_communication}

  def build(%{guard_op: op} = v, _, _) when op in ~w(present attachment_ready),
    do: %{"op" => op, "field" => v.guard_field}

  def build(v, d, _) do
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
