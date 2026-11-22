defmodule InstantflowWeb.FamilyCorrectionComponents do
  use InstantflowWeb, :html

  attr :id, :string, required: true
  attr :correction, :map, required: true
  attr :ticket_id, :integer, required: true
  slot :inner_block

  def instructions(assigns) do
    instruction =
      assigns.correction.instruction ||
        "Entre em contato com a Secretaria e informe o número do registro (##{assigns.ticket_id}) para saber o que corrigir."

    assigns = assign(assigns, :instruction, instruction)

    ~H"""
    <section id={@id} class="family-correction" aria-labelledby={@id <> "-heading"}>
      <h3 id={@id <> "-heading"}>O que corrigir</h3>
      <p id="family-correction-instruction">{@instruction}</p>
      {render_slot(@inner_block)}
    </section>
    """
  end

  def saved_message(%{review_label: label}),
    do: "Alteração salva. Reenvie o registro para a etapa #{label}."

  def saved_message(_), do: "Alteração salva. Reenvie a matrícula para a Secretaria revisar."

  def sent_message(%{review_label: label}), do: "Registro reenviado para a etapa #{label}."
  def sent_message(_), do: "Matrícula reenviada. A Secretaria vai revisar os documentos."
end
