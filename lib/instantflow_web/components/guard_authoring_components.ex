defmodule InstantflowWeb.GuardAuthoringComponents do
  @moduledoc "Transition condition controls in the process builder."
  use InstantflowWeb, :html
  alias Instantflow.WorkflowCatalog.GuardAuthoring

  attr :form, :any, required: true
  attr :definition, :map, required: true
  attr :fields, :list, required: true
  attr :communications, :list, required: true

  def condition(assigns) do
    assigns = assign(assigns, :op, assigns.form[:guard_op].value)

    ~H"""
    <fieldset id="transition-condition">
      <legend>Condição para avançar</legend>
      <.input
        field={@form[:guard_op]}
        type="select"
        label="Tipo de condição"
        options={[
          {"Sem condição adicional", ""},
          {"Campo preenchido", "present"},
          {"Resposta Sim/Não", "boolean_equals"},
          {"Igual", "eq"},
          {"Todos os campos selecionados maiores que zero", "positive_fields"},
          {"Maior que", "gt"},
          {"Maior ou igual", "gte"},
          {"Menor que", "lt"},
          {"Menor ou igual", "lte"},
          {"Pertence à lista", "in"},
          {"Entrega simulada concluída", "delivery_succeeded"},
          {"Comunicação selecionada concluída", "communication_succeeded"},
          {"Arquivo disponível", "attachment_ready"},
          {"Todas as condições", "all"},
          {"Qualquer condição", "any"}
        ]}
      />
      <%= if @op == "boolean_equals" do %>
        <% choices = GuardAuthoring.field_options(@definition, ["boolean"]) %>
        <.input
          field={@form[:guard_field]}
          type="select"
          label="Campo Sim/Não"
          options={choices}
          prompt="Selecione um campo"
          required
        />
        <p :if={choices == []}>Adicione ao formulário um campo do tipo Sim/não.</p>
        <.input
          field={@form[:guard_boolean]}
          type="select"
          label="Resposta exigida para avançar"
          options={[{"Sim", "true"}, {"Não", "false"}]}
          required
        />
      <% end %>
      <.input
        :if={@op == "positive_fields"}
        field={@form[:guard_positive_fields]}
        type="select"
        multiple
        required
        label="Campos que devem ser maiores que zero"
        options={GuardAuthoring.field_options(@definition, ~w(integer money))}
      />
      <.input
        :if={@op in ~w(present attachment_ready eq gt gte lt lte in)}
        field={@form[:guard_field]}
        type="select"
        label="Campo da condição"
        options={@fields}
        prompt="Selecione"
      />
      <.input
        :if={@op in ~w(eq gt gte lt lte in)}
        field={@form[:guard_value]}
        label="Valor (número, true/false, texto ou lista JSON)"
      />
      <.input
        :if={@op == "communication_succeeded"}
        field={@form[:guard_communication]}
        type="select"
        label="Comunicação exigida"
        prompt="Selecione"
        options={@communications}
      />
      <.input
        :if={@op == "delivery_succeeded"}
        field={@form[:guard_kind]}
        type="select"
        label="Entrega da condição"
        options={[
          {"Notificação simulada", "simulate_notification"},
          {"Provisionamento simulado", "simulate_provisioning"},
          {"Pagamento simulado", "simulate_payment"}
        ]}
      />
      <.input
        :if={@op in ~w(all any)}
        field={@form[:guard_json]}
        type="textarea"
        label="Condições agrupadas (JSON declarativo)"
      />
    </fieldset>
    """
  end
end
