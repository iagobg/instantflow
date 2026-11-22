defmodule Instantflow.WorkflowCatalog.ViewContract do
  @moduledoc "Pure bounded configured view references and typed query declarations."
  alias Instantflow.WorkflowCatalog.Definition

  def date_field?(%{"type" => type}), do: type in ~w(date datetime)
  def date_field?(_), do: false

  def scalar_field?(%{"type" => type}),
    do: type not in ~w(attachment directory_reference multiple_choice long_text)

  def scalar_field?(_), do: false

  def validate(d) do
    fields = Definition.fields(d)
    roles = Enum.map(d["role_requirements"], & &1["key"])

    errors =
      Enum.flat_map(d["views"], fn v ->
        path = "views.#{v["key"]}"
        sort = v["sort"] && v["sort"]["field"]

        refs =
          Enum.map(v["filters"] || [], &{"filters", &1}) ++
            [
              {"calendar_field", v["calendar_field"]},
              {"urgency", get_in(v, ["urgency", "field"])},
              {"sort", if(sort not in ["id", "stage", "urgency"], do: sort)}
            ]

        refs = Enum.reject(refs, fn {_option, ref} -> is_nil(ref) end)

        section = Enum.find(d["sections"], &(&1["key"] == v["assignment_section"]))

        cond do
          Enum.any?(v["visibility_roles"] || [], &(&1 not in roles)) ->
            ["#{path}.visibility_roles: papel desconhecido."]

          missing = Enum.find(refs, fn {_, ref} -> not Map.has_key?(fields, ref) end) ->
            ["#{path}.#{elem(missing, 0)}: referência de campo desconhecida."]

          unsupported =
              Enum.find(refs, fn {_, ref} ->
                not scalar_field?(fields[ref])
              end) ->
            ["#{path}.#{elem(unsupported, 0)}: selecione um campo escalar compatível."]

          v["calendar_field"] && not date_field?(fields[v["calendar_field"]]) ->
            ["#{path}.calendar_field: selecione uma data ou instante."]

          v["urgency"] &&
              (fields[v["urgency"]["field"]]["type"] != "single_choice" or
                 Enum.any?(
                   v["urgency"]["values"],
                   &(&1 not in fields[v["urgency"]["field"]]["options"])
                 )) ->
            ["#{path}.urgency: use opções do campo de escolha."]

          sort == "urgency" && is_nil(v["urgency"]) ->
            ["#{path}.sort: declare a urgência antes de ordenar por ela."]

          v["assignment_section"] && (is_nil(section) or is_nil(section["assignment"])) ->
            ["#{path}.assignment_section: selecione uma seção com atribuição nominal."]

          true ->
            []
        end
      end)

    if errors == [], do: :ok, else: {:error, errors}
  end
end
