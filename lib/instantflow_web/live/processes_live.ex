defmodule InstantflowWeb.ProcessesLive do
  use InstantflowWeb, :live_view
  import InstantflowWeb.PaginationControls
  alias Instantflow.WorkflowCatalog.Workspaces

  def mount(_, _, socket) do
    {:ok,
     socket
     |> assign(
       discovery_filters: %{},
       entry_pages: %{"participant" => 1, "inbox" => 1},
       discovery_form: to_form(%{}, as: :discovery)
     )
     |> load()}
  end

  def handle_event("discovery-filter", %{"discovery" => params}, socket),
    do:
      {:noreply,
       socket
       |> assign(
         discovery_filters: Map.put(params, "page", "1"),
         discovery_form: to_form(params, as: :discovery)
       )
       |> load()}

  def handle_event("clear-discovery", _, socket) do
    {:noreply,
     socket
     |> assign(discovery_filters: %{}, discovery_form: to_form(%{}, as: :discovery))
     |> load()}
  end

  def handle_event("entry-page", %{"kind" => kind, "page" => page}, socket)
      when kind in ~w(participant inbox),
      do:
        {:noreply,
         socket
         |> assign(:entry_pages, Map.put(socket.assigns.entry_pages, kind, page))
         |> load()
         |> push_event("results-focus", %{id: "#{kind}-discovery-count"})}

  def handle_event("discovery-page", %{"page" => page}, socket),
    do:
      {:noreply,
       socket
       |> assign(:discovery_filters, Map.put(socket.assigns.discovery_filters, "page", page))
       |> load()
       |> push_event("results-focus", %{id: "directory-results"})}

  def handle_info(_, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    discovered = Workspaces.search(socket.assigns.current_scope, socket.assigns.discovery_filters)
    processes = discovered.rows

    inboxes =
      Instantflow.Delivery.Curated.discovery(socket.assigns.current_scope, %{
        "page" => socket.assigns.entry_pages["inbox"]
      })

    participant_pages =
      Instantflow.WorkflowRuntime.Projections.participant_discovery(
        socket.assigns.current_scope,
        %{"page" => socket.assigns.entry_pages["participant"]}
      )

    query = socket.assigns.discovery_filters["query"]

    external? = socket.assigns.current_scope.role in ~w(external parent)

    socket
    |> assign(:external?, external?)
    |> assign(:page_title, if(external?, do: "Minhas participações", else: "Processos"))
    |> assign(:searching?, is_binary(query) and String.trim(query) != "")
    |> assign(:discovery, Map.delete(discovered, :rows))
    |> assign(
      entry_discovery: %{
        participant: Map.delete(participant_pages, :rows),
        inbox: Map.delete(inboxes, :rows)
      }
    )
    |> stream(:inboxes, inboxes.rows, reset: true)
    |> stream(:processes, processes, reset: true)
    |> stream(:participant_pages, participant_pages.rows, reset: true)
  end

  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      navigation={@workspace_navigation}
      current_page={:processes}
    >
      <div id="destination-directory">
        <header class="destination-heading">
          <div class="collection-title">
            <h1 id={if @external?, do: "participations-heading", else: "processes-heading"}>
              {@page_title}
            </h1>
            <.collection_count
              :if={!@external? && @discovery.total > 0}
              id="process-discovery-count"
              total={@discovery.available}
              matched={@discovery.total}
              nouns={~w(processo processos)}
              compact
            />
            <.collection_count
              :if={@external? && @entry_discovery.participant.total > 0}
              id="participant-discovery-count"
              total={@entry_discovery.participant.total}
              nouns={["página de participação", "páginas de participação"]}
              compact
            />
          </div>
          <.link
            :if={@current_scope.role == "admin"}
            id="create-process"
            navigate={~p"/o/#{@current_scope.organization.slug}/modelos"}
            class="btn"
          >
            <.icon name="hero-plus" /> Criar ou adaptar um processo
          </.link>
        </header>
        <.participations :if={@external?} {assigns} />
        <section
          :if={
            @discovery.total > 0 or @searching? or
              (!@external? && @entry_discovery.participant.total == 0 &&
                 @entry_discovery.inbox.total == 0)
          }
          aria-label="Processos da organização"
        >
          <div :if={@external?} class="collection-title">
            <h2>Processos da organização</h2>
            <.collection_count
              :if={@discovery.total > 0}
              id="process-discovery-count"
              total={@discovery.available}
              matched={@discovery.total}
              nouns={~w(processo processos)}
              compact
            />
          </div>
          <.form
            :if={@discovery.total > 0 or @searching?}
            for={@discovery_form}
            id="process-discovery-filters"
            phx-submit="discovery-filter"
          >
            <.input
              field={@discovery_form[:query]}
              label="Buscar processo"
              placeholder="Buscar processo"
              type="search"
              maxlength="100"
            />
            <button id="process-discovery-filter" class="btn">Buscar</button>
            <button
              :if={@searching?}
              type="button"
              id="clear-process-search"
              class="btn"
              phx-click="clear-discovery"
            >Limpar busca</button>
          </.form>
          <p :if={@discovery.total == 0 && @searching?} id="process-search-empty" role="status">
            Nenhum processo encontrado para essa busca.
          </p>
          <p :if={@discovery.total == 0 && !@searching?} id="processes-empty">
            {if @current_scope.role == "admin",
              do: "Crie um modelo, revise os acessos e publique o primeiro processo da organização.",
              else: "Ainda não há processos disponíveis para você."}
          </p>
          <h3 id="directory-results" tabindex="-1" class="sr-only focus-results-heading">
            Resultados de processos
          </h3>
          <div
            id="installed-processes"
            data-results-focus="directory-results"
            phx-update="stream"
            class="destination-list"
          >
            <article :for={{id, version} <- @streams.processes} id={id} class="destination-row">
              <.link
                id={"open-process-#{version.workflow_id}"}
                class="destination-link"
                navigate={~p"/o/#{@current_scope.organization.slug}/processos/#{version.workflow_id}"}
              >
                <span><strong>{version.definition["name"]}</strong><small :if={
                  version.definition["description"] not in [nil, ""]
                }>{version.definition["description"]}</small></span>
                <.icon name="hero-arrow-right" />
              </.link>
              <details
                :if={Workspaces.pages(version.definition) != []}
                class="destination-pages"
                id={"pages-#{version.workflow_id}"}
                phx-mounted={JS.ignore_attributes("open")}
              >
                <summary aria-label={"Páginas de " <> version.definition["name"]}>Páginas</summary>
                <ul>
                  <li :for={page <- Workspaces.pages(version.definition)}>{page["label"]}</li>
                </ul>
              </details>
            </article>
          </div>
          <.page_nav
            id="process-discovery"
            focus="directory-results"
            event="discovery-page"
            page={@discovery.page}
            pages={@discovery.pages}
            label="Páginas de processos"
          />
        </section>
        <.participations :if={!@external? && @entry_discovery.participant.total > 0} {assigns} />
        <section :if={@entry_discovery.inbox.total > 0} aria-labelledby="inboxes-heading">
          <div class="collection-title">
            <h2 id="inboxes-heading">Caixas de mensagens</h2>
            <.collection_count
              id="inbox-discovery-count"
              total={@entry_discovery.inbox.total}
              nouns={["caixa de mensagens", "caixas de mensagens"]}
              compact
            />
          </div>
          <div
            id="communication-entry-pages"
            data-results-focus="inbox-discovery-count"
            phx-update="stream"
            class="destination-list"
          >
            <article :for={{id, inbox} <- @streams.inboxes} id={id}>
              <.link
                id={"inbox-entry-#{inbox.id}"}
                class="destination-link"
                navigate={
                  ~p"/o/#{@current_scope.organization.slug}/processos/#{inbox.id}/comunicacoes"
                }
              >
                <strong>{inbox.label}</strong><.icon name="hero-arrow-right" />
              </.link>
            </article>
          </div>
          <.page_nav
            id="inbox-discovery"
            focus="inbox-discovery-count"
            event="entry-page"
            kind="inbox"
            page={@entry_discovery.inbox.page}
            pages={@entry_discovery.inbox.pages}
            label="Páginas de caixas de mensagens"
          />
        </section>
      </div>
    </Layouts.app>
    """
  end

  defp participations(assigns) do
    ~H"""
    <section aria-labelledby="participations-heading">
      <div :if={!@external?} class="collection-title">
        <h2 id="participations-heading">Minhas participações</h2>
        <.collection_count
          id="participant-discovery-count"
          total={@entry_discovery.participant.total}
          nouns={["página de participação", "páginas de participação"]}
          compact
        />
      </div>
      <p :if={@entry_discovery.participant.total == 0} id="participations-empty">
        Nenhum registro compartilhado com você no momento.
      </p>
      <div
        id="participant-entry-pages"
        data-results-focus="participant-discovery-count"
        phx-update="stream"
        class="destination-list"
      >
        <article :for={{id, page} <- @streams.participant_pages} id={id}>
          <.link
            id={"participant-entry-#{page.workflow_id}-#{page.key}"}
            class="destination-link"
            navigate={
              ~p"/o/#{@current_scope.organization.slug}/processos/#{page.workflow_id}/participacao/#{page.key}"
            }
          >
            <span><strong>{page.process_label}</strong><small>{page.label}</small></span><.icon name="hero-arrow-right" />
          </.link>
        </article>
      </div>
      <.page_nav
        id="participant-discovery"
        focus="participant-discovery-count"
        event="entry-page"
        kind="participant"
        page={@entry_discovery.participant.page}
        pages={@entry_discovery.participant.pages}
        label="Páginas de participações"
      />
    </section>
    """
  end
end
