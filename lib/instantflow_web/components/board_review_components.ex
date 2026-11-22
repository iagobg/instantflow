defmodule InstantflowWeb.BoardReviewComponents do
  use InstantflowWeb, :html

  attr :ticket_id, :integer, required: true
  attr :stage_label, :string, default: nil
  attr :fields, :list, required: true
  attr :actions, :list, required: true
  attr :form, Phoenix.HTML.Form, required: true
  attr :notice, :string, default: nil
  attr :stale?, :boolean, default: false
  attr :handoff, :map, default: nil
  attr :family_correction, :map, default: nil

  def review_panel(assigns) do
    selected = Enum.find(assigns.actions, &(&1.id == assigns.form[:edge].value))
    assigns = assign(assigns, selected: selected, blocked?: is_nil(selected) or assigns.stale?)

    ~H"""
    <section id="board-review-panel" aria-labelledby="board-review-heading" class="board-review-panel">
      <header
        id={"board-review-title-#{@form[:token].value}"}
        phx-mounted={JS.focus(to: "#board-review-heading")}
      >
        <h3 id="board-review-heading" tabindex="-1">Revisar registro #{@ticket_id}</h3>
        <p :if={@stage_label}>Etapa atual · <strong>{@stage_label}</strong></p>
      </header>
      <InstantflowWeb.FamilyCorrectionComponents.instructions
        :if={@family_correction}
        id="board-family-correction"
        correction={@family_correction}
        ticket_id={@ticket_id}
      />
      <dl :if={@fields != []} class="board-review-fields">
        <div :for={field <- @fields}>
          <dt>{field.label}</dt>
          <dd>{field.value}</dd>
        </div>
      </dl>
      <p :if={@notice} id="board-review-notice" role="alert">{@notice}</p>
      <.link :if={@handoff} id="board-review-handoff" navigate={@handoff.path} class="btn">
        {@handoff.label}
      </.link>
      <.form
        for={@form}
        id="board-review-form"
        data-ticket-id={@ticket_id}
        phx-change="board-review-change"
        phx-submit="board-confirm"
        phx-auto-recover="ignore"
      >
        <input type="hidden" name={@form[:token].name} value={@form[:token].value} />
        <.input
          :if={@actions != []}
          field={@form[:edge]}
          id="board-review-edge"
          type="select"
          label="Ação"
          prompt="Escolha uma ação"
          options={Enum.map(@actions, &{option_label(&1), &1.id})}
          disabled={@stale?}
          required
        />
        <.input
          :if={@selected && @selected[:family_instruction?]}
          type="textarea"
          field={@form[:family_instruction]}
          id="board-review-family-instruction"
          label="Orientação para a família (obrigatória)"
          placeholder="Descreva o que a família precisa corrigir."
          disabled={@stale?}
          maxlength="2000"
          required
        />
        <.input
          :if={@selected && @selected.require_reason}
          type="textarea"
          field={@form[:reason]}
          id="board-review-reason"
          label={
            if @selected[:family_instruction?],
              do: "Motivo interno da decisão (obrigatório)",
              else: "Motivo da decisão (obrigatório)"
          }
          disabled={@stale?}
          maxlength="2000"
          required
        />
        <div class="board-review-controls">
          <button
            :if={@actions != [] && !@stale?}
            id="board-review-confirm"
            type="submit"
            class="btn primary"
            disabled={@blocked?}
            data-authoritative
            data-blocked={to_string(@blocked?)}
            phx-disable-with="Confirmando…"
          >Confirmar ação</button>
          <button
            :if={@stale?}
            id="board-review-refresh"
            type="button"
            class="btn primary"
            phx-click="board-refresh-review"
          >Revisar dados atuais</button>
          <button id="board-review-cancel" type="button" class="btn" phx-click="board-cancel">Fechar</button>
        </div>
      </.form>
    </section>
    """
  end

  defp option_label(%{label: label, destination: destination}) when is_binary(destination),
    do: "#{label} → #{destination}"

  defp option_label(action), do: action.label

  attr :scope_key, :string, required: true

  def receipt_status(assigns) do
    ~H"""
    <p
      id="board-receipt-status"
      role="status"
      phx-hook="BoardReceipt"
      phx-update="ignore"
      data-scope-key={@scope_key}
    >
    </p>
    """
  end
end
