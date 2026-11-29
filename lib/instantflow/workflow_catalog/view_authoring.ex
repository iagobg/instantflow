defmodule Instantflow.WorkflowCatalog.ViewAuthoring do
  @moduledoc "Visual authoring of configured record views and calendar date sources."
  alias Instantflow.WorkflowCatalog.{Definition, ViewContract}

  def types do
    %{
      columns: {:array, :string},
      visibility_roles: {:array, :string},
      view_filters: {:array, :string},
      sort_field: :string,
      sort_direction: :string,
      calendar_field: :string,
      urgency_field: :string,
      urgency_values: :string,
      assignment_section: :string
    }
  end

  def form(view) do
    %{
      columns: view["columns"] || [],
      visibility_roles: view["visibility_roles"] || [],
      view_filters: view["filters"] || [],
      sort_field: get_in(view, ["sort", "field"]) || "id",
      sort_direction: get_in(view, ["sort", "direction"]) || "desc",
      calendar_field: view["calendar_field"] || "",
      urgency_field: get_in(view, ["urgency", "field"]) || "",
      urgency_values: Enum.join(get_in(view, ["urgency", "values"]) || [], "\n"),
      assignment_section: view["assignment_section"] || ""
    }
  end

  def field_options(fields) do
    options = Enum.sort_by(fields, fn {ref, field} -> {field["label"], ref} end)

    %{
      dates: options_for(options, &ViewContract.date_field?/1),
      scalars: options_for(options, &ViewContract.scalar_field?/1),
      choices: options_for(options, &(&1["type"] == "single_choice"))
    }
  end

  defp options_for(fields, predicate) do
    for {ref, field} <- fields, predicate.(field), do: {field["label"] <> " · " <> ref, ref}
  end

  def new_calendar([{_label, date}]) do
    %{"type" => "calendar", "calendar_field" => date, "columns" => [date, "stage"]}
  end

  def new_calendar(_), do: %{"type" => "calendar", "columns" => ["stage"]}

  def move_column(columns, ref, direction)
      when is_list(columns) and length(columns) in 2..50 and direction in ["up", "down"] do
    with index when is_integer(index) <- Enum.find_index(columns, &(&1 == ref)),
         offset = if(direction == "up", do: -1, else: 1),
         target = index + offset,
         true <- target >= 0 and target < length(columns) do
      {:ok, columns |> List.delete_at(index) |> List.insert_at(target, ref)}
    else
      _ -> :error
    end
  end

  def move_column(_, _, _), do: :error

  def implicit_calendar?(%{"type" => "calendar"} = view), do: is_nil(view["calendar_field"])
  def implicit_calendar?(_), do: false

  def validate_calendar(old, %{"type" => "calendar"} = view, definition) do
    date = view["calendar_field"]

    if (is_nil(date) and implicit_calendar?(old)) or
         ViewContract.date_field?(Definition.fields(definition)[date]),
       do: :ok,
       else:
         {:error,
          {:invalid_definition, ["Escolha um campo de data ou instante para o calendário."]}}
  end

  def validate_calendar(_old, _view, _definition), do: :ok

  def build(values, old) do
    view = %{
      "key" => values.key,
      "label" => values.label,
      "type" => values.type,
      "columns" => values.columns
    }

    sort = %{"field" => values.sort_field, "direction" => values.sort_direction}

    view =
      if Map.has_key?(old, "sort") or sort != %{"field" => "id", "direction" => "desc"},
        do: Map.put(view, "sort", sort),
        else: view

    view =
      if Map.has_key?(old, "filters") or values.view_filters != [],
        do: Map.put(view, "filters", values.view_filters),
        else: view

    view
    |> optional("visibility_roles", values.visibility_roles)
    |> optional("calendar_field", values.calendar_field)
    |> optional("assignment_section", values.assignment_section)
    |> optional("urgency", urgency(values))
  end

  defp urgency(%{urgency_field: field}) when field in [nil, ""], do: nil

  defp urgency(values) do
    %{
      "field" => values.urgency_field,
      "values" => String.split(values.urgency_values || "", "\n", trim: true)
    }
  end

  defp optional(view, _key, value) when value in [nil, "", []], do: view
  defp optional(view, key, value), do: Map.put(view, key, value)
end
