defmodule InstantflowWeb.ViewAuthoringComponents do
  @moduledoc "Builder controls for configured record views."
  use InstantflowWeb, :html

  attr :form, :any, required: true
  attr :fields, :list, required: true
  attr :view_fields, :map, required: true
  attr :roles, :list, required: true
  attr :assignments, :list, required: true
  attr :original, :map, required: true
  attr :locked, :boolean, required: true

  def settings(assigns) do
    all = [{"Etapa", "stage"}, {"Departamento atribuído", "assigned_department"} | assigns.fields]
    selected = List.wrap(assigns.form[:columns].value) |> Enum.reject(&(&1 == ""))
    ranks = selected |> Enum.with_index() |> Map.new()
    count = length(selected)

    # The select submits in DOM order, including when LiveView recovers the form.
    columns = Enum.sort_by(all, fn {_label, ref} -> Map.get(ranks, ref, count) end)

    assigns =
      assign(assigns,
        columns: columns,
        selected: Enum.filter(columns, fn {_label, ref} -> Map.has_key?(ranks, ref) end),
        implicit_date:
          Instantflow.WorkflowCatalog.ViewAuthoring.implicit_calendar?(assigns.original)
      )

    ~H"""
    <div id="view-authoring">
      <.input
        field={@form[:type]}
        type="select"
        label="Visualização"
        options={[
          {"Tabela", "table"},
          {"Quadro por etapa", "board"},
          {"Calendário", "calendar"},
          {"Atribuições", "assignments"}
        ]}
      />
      <div :if={@form[:type].value == "calendar" || @form[:calendar_field].value not in [nil, ""]}>
        <.input
          field={@form[:calendar_field]}
          type="select"
          label="Data de referência do calendário"
          prompt={if @implicit_date, do: "Usar a data das colunas", else: "Escolha um campo de data"}
          options={@view_fields.dates}
          required={@form[:type].value == "calendar" && !@implicit_date}
        />
        <p :if={@view_fields.dates == []} id="calendar-date-needed">
          Adicione um campo do tipo Data ou Instante a uma seção para usá-lo no calendário.
        </p>
      </div>
      <.input field={@form[:columns]} type="select" multiple label="Colunas" options={@columns} />
      <fieldset :if={length(@selected) > 1} id="view-column-order" class="view-column-order">
        <legend>Ordem das colunas</legend>
        <ol aria-live="polite" aria-relevant="all">
          <li :for={{{label, ref}, index} <- Enum.with_index(@selected)} id={"view-column-#{ref}"}>
            <span>{label}</span>
            <div>
              <button
                :for={
                  {direction, action, boundary} <- [
                    {"up", "Subir", 0},
                    {"down", "Descer", length(@selected) - 1}
                  ]
                }
                type="button"
                id={"view-column-#{direction}-#{ref}"}
                class="btn"
                phx-click="move-view-column"
                phx-value-column={ref}
                phx-value-direction={direction}
                aria-label={"#{action} coluna #{label}"}
                disabled={@locked or index == boundary}
              >{action}</button>
            </div>
          </li>
        </ol>
      </fieldset>
      <.input
        field={@form[:visibility_roles]}
        type="select"
        multiple
        label="Visibilidade (vazio usa acesso ao registro)"
        options={@roles}
      />
      <.input
        field={@form[:view_filters]}
        type="select"
        multiple
        label="Filtros por campos escalares"
        options={@view_fields.scalars}
      />
      <.input
        field={@form[:sort_field]}
        type="select"
        label="Ordenar por"
        options={[
          {"Registro", "id"},
          {"Etapa", "stage"},
          {"Urgência declarada", "urgency"} | @view_fields.scalars
        ]}
      />
      <.input
        field={@form[:sort_direction]}
        type="select"
        label="Direção"
        options={[{"Crescente", "asc"}, {"Decrescente", "desc"}]}
      />
      <.input
        field={@form[:urgency_field]}
        type="select"
        label="Campo de urgência"
        prompt="Não configurado"
        options={@view_fields.choices}
      />
      <.input
        field={@form[:urgency_values]}
        type="textarea"
        label="Urgências em ordem (a primeira é a mais alta)"
      />
      <.input
        field={@form[:assignment_section]}
        type="select"
        label="Seção com atribuição nominal"
        prompt="Não configurado"
        options={@assignments}
      />
    </div>
    """
  end
end
