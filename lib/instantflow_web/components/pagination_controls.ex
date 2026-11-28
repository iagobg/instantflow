defmodule InstantflowWeb.PaginationControls do
  @moduledoc "Counts and navigation for authorized result collections."
  use InstantflowWeb, :html

  attr :id, :string, required: true
  attr :total, :integer, required: true
  attr :matched, :integer, default: nil
  attr :nouns, :list, required: true
  attr :compact, :boolean, default: false

  def collection_count(%{nouns: [singular, plural]} = assigns) do
    assigns = assign(assigns, :noun, if(assigns.total == 1, do: singular, else: plural))

    ~H"""
    <span id={@id} tabindex="-1" class="collection-count" role="status" aria-atomic="true">
      <span :if={@matched != nil && @matched != @total}>{@matched} de </span>{@total}<span class={
        if @compact, do: "sr-only"
      }>{" " <> @noun}</span>
    </span>
    """
  end

  attr :id, :string, required: true
  attr :info, :map, required: true
  attr :event, :string, required: true
  attr :kind, :string, default: nil
  attr :nouns, :list, default: ~w(resultado resultados)

  def pagination(assigns) do
    ~H"""
    <.collection_count id={@id <> "-count"} total={@info.total} nouns={@nouns} />
    <.page_nav id={@id} page={@info.page} pages={@info.pages} event={@event} kind={@kind} />
    """
  end

  attr :id, :string, required: true
  attr :page, :integer, required: true
  attr :pages, :integer, required: true
  attr :event, :string, required: true
  attr :kind, :string, default: nil
  attr :label, :string, default: "Páginas de resultados"

  attr :focus, :string, default: nil

  def page_nav(assigns) do
    ~H"""
    <nav
      :if={@pages > 1}
      id={@id <> "-pagination"}
      data-results-focus={@focus}
      class="collection-pagination"
      aria-label={@label}
    >
      <button
        type="button"
        class="btn"
        id={@id <> "-previous"}
        phx-click={@event}
        phx-value-kind={@kind}
        phx-value-page={@page - 1}
        disabled={@page <= 1}
      >Anterior</button>
      <span id={@id <> "-page"} aria-live="polite">Página {@page} de {@pages}</span>
      <button
        type="button"
        class="btn"
        id={@id <> "-next"}
        phx-click={@event}
        phx-value-kind={@kind}
        phx-value-page={@page + 1}
        disabled={@page >= @pages}
      >Próxima</button>
    </nav>
    """
  end
end
