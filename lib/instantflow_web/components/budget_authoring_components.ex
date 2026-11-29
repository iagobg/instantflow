defmodule InstantflowWeb.BudgetAuthoringComponents do
  use InstantflowWeb, :html

  @operations [
    {"Reservar saldo", "reserve"},
    {"Registrar despesa da reserva", "post"},
    {"Liberar reserva", "release"},
    {"Conferir recebimento", "complete"},
    {"Estornar despesa", "reverse"}
  ]

  def operation_label(value),
    do: Enum.find_value(@operations, fn {label, operation} -> operation == value && label end)

  attr :form, :any, required: true
  attr :budgets, :list, required: true
  attr :amounts, :list, required: true
  attr :quantities, :list, required: true

  def effect(assigns) do
    assigns =
      assign(assigns, operation: assigns.form[:finance_operation].value, operations: @operations)

    ~H"""
    <fieldset id="transition-budget">
      <legend>Orçamento da transição</legend>
      <.input
        field={@form[:finance_operation]}
        type="select"
        label="Efeito ao confirmar"
        prompt="Sem efeito no orçamento"
        options={@operations}
      />
      <%= if @operation in ~w(reserve post release complete reverse) do %>
        <p id="budget-effect-description">{description(@operation)}</p>
        <.input
          field={@form[:account_binding]}
          type="select"
          label="Vínculo de orçamento"
          options={@budgets}
          prompt="Escolha um orçamento"
          required
        />
        <p :if={@budgets == []}>
          Adicione um vínculo do tipo Orçamento em Formulário e regras do processo.
        </p>
        <.input
          :if={@operation in ~w(reserve post)}
          field={@form[:amount_field]}
          type="select"
          label="Campo do valor total (BRL)"
          prompt="Escolha um campo de dinheiro"
          options={@amounts}
          required
        />
        <p :if={@operation in ~w(reserve post) && @amounts == []}>
          Adicione ao formulário um campo do tipo Dinheiro com moeda BRL.
        </p>
        <%= if @operation == "complete" do %>
          <.input
            field={@form[:quantity_field]}
            type="select"
            label="Quantidade solicitada"
            prompt="Escolha um campo inteiro"
            options={@quantities}
            required
          />
          <.input
            field={@form[:received_field]}
            type="select"
            label="Quantidade recebida"
            prompt="Escolha um campo inteiro"
            options={@quantities}
            required
          />
          <p :if={length(@quantities) < 2}>
            Adicione campos inteiros distintos para as quantidades solicitada e recebida.
          </p>
        <% end %>
      <% end %>
    </fieldset>
    """
  end

  defp description("reserve"),
    do:
      "A reserva exige saldo disponível e aprovação de outra pessoa com acesso financeiro no departamento da conta."

  defp description("post"),
    do: "Converte a reserva em despesa. O valor do pedido deve corresponder ao valor reservado."

  defp description("release"),
    do:
      "Devolve o valor reservado ao saldo disponível. Pode ser usada no cancelamento ou na devolução para revisão."

  defp description("complete"),
    do:
      "Confirma o recebimento quando a despesa já foi registrada e a quantidade recebida corresponde à solicitada."

  defp description("reverse"),
    do:
      "Devolve ao orçamento o valor da despesa registrada. Exige motivo e outra pessoa com permissão de estorno no departamento da conta."
end
