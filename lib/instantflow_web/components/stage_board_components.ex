defmodule InstantflowWeb.StageBoardComponents do
  @moduledoc "Shared presentation for staff and participant stage boards."
  use InstantflowWeb, :html

  # Using only the public key keeps the tint stable when filters, pages or access change.
  def stage_tone(key), do: rem(:erlang.crc32(key), 7)

  attr :heading, :string, required: true, values: ["h4", "h5"]
  attr :link_id, :string, required: true
  attr :ticket_id, :integer, required: true
  attr :title, :string, required: true
  attr :navigate, :string, required: true
  attr :actionable?, :boolean, required: true

  def card_heading(assigns) do
    assigns = assign(assigns, :show_ref?, assigns.title != "Registro ##{assigns.ticket_id}")

    ~H"""
    <header class="board-card-heading">
      <.dynamic_tag tag_name={@heading} class="board-card-title">
        <.link
          id={@link_id}
          navigate={@navigate}
          aria-label={if @show_ref?, do: "##{@ticket_id} · #{@title}"}
        >
          <span :if={@show_ref?} class="board-card-ref">#{@ticket_id}</span>
          <span class="board-card-name">{@title}</span>
        </.link>
      </.dynamic_tag>
      <button
        :if={@actionable?}
        id={"board-action-#{@ticket_id}"}
        type="button"
        class="board-card-action"
        aria-label={"Ações do registro ##{@ticket_id}"}
        aria-controls="board-review-panel"
        phx-click="board-review"
        phx-value-id={@ticket_id}
      >Ações</button>
    </header>
    """
  end
end
