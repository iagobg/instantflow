defmodule InstantflowWeb.MessagesLive do
  use InstantflowWeb, :live_view
  import InstantflowWeb.PaginationControls, only: [collection_count: 1]
  alias Instantflow.Delivery.Curated

  def mount(_, _, socket), do: {:ok, assign(socket, page_title: "Mensagens compartilhadas")}

  def handle_params(params, _, socket) do
    id =
      case Integer.parse(params["workflow_id"]) do
        {n, ""} when n > 0 -> n
        _ -> -1
      end

    paging? =
      socket.assigns[:workflow_id] == id && socket.assigns.params["page"] != params["page"]

    socket = socket |> assign(workflow_id: id, params: params) |> load()

    {:noreply,
     if(paging?, do: push_event(socket, "results-focus", %{id: "inbox-results"}), else: socket)}
  end

  def handle_info(_, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    data =
      Curated.inbox(
        socket.assigns.current_scope,
        socket.assigns.workflow_id,
        socket.assigns.params
      )

    socket |> assign(data: Map.drop(data, [:rows])) |> stream(:messages, data.rows, reset: true)
  end

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} navigation={@workspace_navigation}>
      <.link navigate={~p"/o/#{@current_scope.organization.slug}/processos"}>Processos</.link>
      <div class="collection-title">
        <h1 id="inbox-results" tabindex="-1">Mensagens compartilhadas</h1>
        <.collection_count
          :if={@data.total > 0}
          id="message-count"
          total={@data.total}
          nouns={~w(mensagem mensagens)}
          compact
        />
      </div>
      <p :if={@data.total == 0} id="messages-empty" role="status">
        Nenhuma mensagem compartilhada com você.
      </p>
      <p :if={@data.total > 0} class="collection-note">Simulação de entrega</p>
      <div id="curated-inbox" data-results-focus="inbox-results" phx-update="stream">
        <article :for={{id, message} <- @streams.messages} id={id} class="card">
          <h2>{message.label}</h2><p>{Instantflow.Presentation.message_status(message.status)}</p>
          <dl>
            <div :for={field <- message.display_content}>
              <dt>{field.label}</dt><dd>{field.value}</dd>
            </div>
          </dl>
        </article>
      </div>
      <nav
        :if={@data.pages > 1}
        id="message-pages"
        data-results-focus="inbox-results"
        class="collection-pagination"
        aria-label="Páginas de mensagens"
      >
        <.link
          :if={@data.page > 1}
          class="btn"
          id="messages-previous"
          patch={
            ~p"/o/#{@current_scope.organization.slug}/processos/#{@workflow_id}/comunicacoes?page=#{@data.page - 1}"
          }
        >Anterior</.link>
        <span id="messages-page" aria-live="polite">Página {@data.page} de {@data.pages}</span>
        <.link
          :if={@data.page < @data.pages}
          class="btn"
          id="messages-next"
          patch={
            ~p"/o/#{@current_scope.organization.slug}/processos/#{@workflow_id}/comunicacoes?page=#{@data.page + 1}"
          }
        >Próxima</.link>
      </nav>
    </Layouts.app>
    """
  end
end
