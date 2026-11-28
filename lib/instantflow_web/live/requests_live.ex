defmodule InstantflowWeb.RequestsLive do
  use InstantflowWeb, :live_view
  import InstantflowWeb.PaginationControls
  alias Instantflow.{WorkflowCatalog, WorkflowRuntime}
  alias Instantflow.WorkflowCatalog.Views
  alias InstantflowWeb.{ProjectionDisplay, RecordNavigation}

  def mount(_params, _session, socket) do
    if connected?(socket),
      do:
        Phoenix.PubSub.subscribe(
          Instantflow.PubSub,
          WorkflowRuntime.list_topic(socket.assigns.current_scope)
        )

    {:ok,
     assign(socket,
       page_title: "Solicitações",
       create_key: Ecto.UUID.generate(),
       form: to_form(%{}, as: :request)
     )}
  end

  def handle_params(params, _, socket) do
    params = RecordNavigation.queue_params(params)
    filters = Map.take(params, ~w(query stage page))
    page = params["view_page"] || 1

    {:noreply,
     socket
     |> assign(
       filters: filters,
       filter_form: to_form(filters, as: :filter),
       selected_view: params["view"],
       selected_page: page,
       view_options_page: page,
       focus_ticket: params["focus_ticket"]
     )
     |> load()}
  end

  def handle_event("filter", %{"filter" => filters}, socket),
    do: {:noreply, patch_queue(socket, Map.take(filters, ~w(query stage)))}

  def handle_event("page", %{"page" => page}, socket),
    do:
      {:noreply,
       socket
       |> patch_queue(Map.put(socket.assigns.filters, "page", page))
       |> push_event("results-focus", %{id: "requests-count"})}

  def handle_event("clear-filters", _, socket), do: {:noreply, patch_queue(socket, %{})}

  def handle_event("view-options-page", %{"page" => page}, socket) do
    choices = Views.discovery(socket.assigns.current_scope, %{"page" => page})
    {:noreply, put_choices(socket, choices)}
  end

  def handle_event("configured-view", %{"key" => key}, socket) do
    {:noreply,
     socket
     |> assign(
       selected_view: key,
       selected_page: if(key == "", do: 1, else: socket.assigns.view_options_page)
     )
     |> patch_queue(Map.delete(socket.assigns.filters, "page"))}
  end

  def handle_event(event, _, socket) when event in ["reconcile", "heartbeat"],
    do: {:noreply, load(socket)}

  def handle_event("create", %{"request" => %{"workflow_id" => id}}, socket) do
    case Integer.parse(id) do
      {id, ""} ->
        case WorkflowRuntime.command(socket.assigns.current_scope, %{
               "operation" => "create",
               "key" => socket.assigns.create_key,
               "workflow_id" => id
             }) do
          {:ok, result} ->
            {:noreply,
             push_navigate(socket,
               to:
                 record_path(
                   socket.assigns.current_scope,
                   result["ticket_id"],
                   socket.assigns.queue_context
                 )
             )}

          {:error, error} ->
            {:noreply, put_flash(socket, :error, InstantflowWeb.RuntimeErrors.message(error))}
        end

      _ ->
        {:noreply, put_flash(socket, :error, "Selecione um fluxo válido.")}
    end
  end

  def handle_info(event, socket)
      when event in [:requests_changed, :reconcile, :permissions_changed, :workspaces_changed],
      do: {:noreply, load(socket)}

  defp patch_queue(socket, filters) do
    params =
      Map.merge(filters, %{
        "view" => socket.assigns.selected_view,
        "view_page" => socket.assigns.selected_page
      })

    push_patch(socket,
      to: RecordNavigation.queue_path(socket.assigns.current_scope, params),
      replace: true
    )
  end

  defp load(socket) do
    versions =
      WorkflowCatalog.available(socket.assigns.current_scope)
      |> Enum.reject(&Instantflow.WorkflowCatalog.Workspaces.operational?(&1.definition))

    discovery =
      Views.discovery(socket.assigns.current_scope, %{"page" => socket.assigns.view_options_page})

    selected =
      if socket.assigns.selected_view not in [nil, ""] do
        Enum.find(discovery.rows, &(&1.id == socket.assigns.selected_view && &1.type != "board")) ||
          selected_view(socket.assigns.current_scope, socket.assigns.selected_view)
      end

    socket
    |> assign(
      view: selected,
      options: Enum.map(versions, &{&1.definition["name"], &1.workflow_id})
    )
    |> put_choices(discovery)
    |> load_records(selected)
  end

  # A new publication can move a still-authorized choice off its former discovery page.
  defp selected_view(scope, id) do
    with [workflow, key] <- String.split(id, ":", parts: 2),
         {number, ""} when number > 0 and number < 9_223_372_036_854_775_807 <-
           Integer.parse(workflow),
         [choice] <- Views.discovery(scope, %{"workflow_id" => number, "view_key" => key}).rows,
         true <- choice.type != "board" do
      choice
    else
      _ -> nil
    end
  end

  defp put_choices(socket, discovery) do
    socket
    |> assign(view_options_page: discovery.page, view_discovery: Map.delete(discovery, :rows))
    |> stream(:choices, discovery.rows, reset: true)
  end

  defp load_records(socket, nil) do
    result = WorkflowRuntime.search(socket.assigns.current_scope, socket.assigns.filters)

    stages =
      Enum.map(Enum.sort(result.counts), fn {key, n} ->
        {"#{result.stage_labels[key] || key} (#{n})", key}
      end)

    socket
    |> assign(selected_view: nil, columns: [], calendar?: false)
    |> assign_results(result, result.filtered, result.total, stages)
    |> stream(:tickets, result.tickets, reset: true)
    |> stream(:configured_rows, [], reset: true)
  end

  defp load_records(socket, view) do
    result =
      Views.search(
        socket.assigns.current_scope,
        view.workflow_id,
        view.key,
        socket.assigns.filters
      )

    stages = Enum.map(result.stages, &{"#{&1.label} (#{&1.count})", &1.id})

    socket
    |> assign(
      columns: result.columns,
      calendar?: view.type == "calendar" or Enum.any?(result.rows, &(&1.type == "calendar"))
    )
    |> assign_results(result, result.total, Enum.sum_by(result.stages, & &1.count), stages)
    |> stream(:configured_rows, result.rows, reset: true)
    |> stream(:tickets, [], reset: true)
  end

  defp assign_results(socket, result, matched, total, stages) do
    filters = socket.assigns.filters
    stage = filters["stage"]

    stages =
      if stage not in [nil, ""] and not Enum.any?(stages, fn {_, key} -> key == stage end),
        do: [{"Etapa sem resultados", stage} | stages],
        else: stages

    assign(socket,
      queue_context: %{
        "source" => "queue",
        "filters" => Map.put(filters, "page", result.page),
        "view" => socket.assigns.selected_view,
        "view_page" => socket.assigns.selected_page
      },
      page: result.page,
      pages: result.pages,
      matched: matched,
      total: total,
      filtering?: filters["query"] not in [nil, ""] or stage not in [nil, ""],
      stage_options: stages
    )
  end

  defp record_path(scope, id, context) do
    RecordNavigation.with_context(
      ~p"/o/#{scope.organization.slug}/solicitacoes/#{id}",
      Map.put(context, "focus_ticket", id)
    )
  end

  attr :id, :string, required: true
  attr :labelledby, :string, required: true
  slot :inner_block, required: true

  defp queue_panel(assigns) do
    ~H"""
    <dialog
      id={@id}
      class="queue-popover"
      popover="auto"
      closedby="any"
      aria-labelledby={@labelledby}
      phx-mounted={JS.ignore_attributes("open")}
    >
      <.focus_wrap id={"#{@id}-focus"} class="queue-panel-focus">
        {render_slot(@inner_block)}
      </.focus_wrap>
    </dialog>
    """
  end

  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      navigation={@workspace_navigation}
      current_page={:requests}
    >
      <section id="request-queue" aria-labelledby="queue-heading">
        <div id="requests-connection" phx-hook="Collaboration" phx-update="ignore"></div>
        <span id="queue-return" phx-hook="QueueReturn" data-ticket={@focus_ticket} hidden></span>
        <span id="queue-sheet-controls" phx-hook="QueueSheets" phx-update="ignore" hidden></span>
        <header class="queue-heading">
          <h1 id="queue-heading">Solicitações</h1>
          <button
            :if={@options != []}
            id="queue-create-toggle"
            type="button"
            class="btn primary"
            aria-haspopup="dialog"
            popovertarget="queue-create-panel"
          ><.icon name="hero-plus" /> Nova solicitação</button>
        </header>
        <.queue_panel
          :if={@options != []}
          id="queue-create-panel"
          labelledby="queue-create-heading"
        >
          <header class="queue-panel-heading">
            <h2 id="queue-create-heading">Nova solicitação</h2>
            <button
              id="queue-create-close"
              type="button"
              popovertarget="queue-create-panel"
              popovertargetaction="hide"
              aria-label="Fechar criação"
            ><.icon name="hero-x-mark" /></button>
          </header>
          <.form for={@form} id="new-request-form" phx-submit="create">
            <.input
              field={@form[:workflow_id]}
              type="select"
              label="Fluxo de trabalho"
              options={@options}
              prompt="Selecione um fluxo"
              autofocus
              required
            />
            <div class="queue-create-actions">
              <.link
                id="all-creatable-processes"
                navigate={~p"/o/#{@current_scope.organization.slug}/processos"}
              >Ver todos os processos</.link>
              <button
                id="new-request"
                class="btn primary"
                data-authoritative
                phx-disable-with="Criando…"
              >Criar solicitação</button>
            </div>
          </.form>
        </.queue_panel>

        <div class="queue-toolbar">
          <button
            :if={@view_discovery.total > 0}
            id="queue-view-toggle"
            type="button"
            class="queue-view-toggle"
            aria-haspopup="dialog"
            popovertarget="configured-views"
            aria-label={"Escolher visualização. Atual: #{if @view, do: @view.label, else: "Todas as solicitações"}"}
          >
            <.icon name="hero-queue-list" /><span>{if @view,
              do: @view.label,
              else: "Todas as solicitações"}</span>
            <.icon name="hero-chevron-down" />
          </button>
          <.queue_panel
            :if={@view_discovery.total > 0}
            id="configured-views"
            labelledby="view-picker-heading"
          >
            <header class="queue-panel-heading">
              <h2 id="view-picker-heading">Visualizações</h2>
              <button
                id="queue-view-close"
                type="button"
                popovertarget="configured-views"
                popovertargetaction="hide"
                aria-label="Fechar visualizações"
              ><.icon name="hero-x-mark" /></button>
            </header>
            <button
              id="queue-view-all"
              type="button"
              class="queue-choice"
              phx-click="configured-view"
              phx-value-key=""
              autofocus={is_nil(@view)}
              popovertarget="configured-views"
              popovertargetaction="hide"
              aria-pressed={to_string(is_nil(@view))}
            >Todas as solicitações</button>
            <div id="queue-view-choices" phx-update="stream">
              <div :for={{id, choice} <- @streams.choices} id={id}>
                <.link
                  :if={choice.type == "board"}
                  id={"queue-view-#{choice.workflow_id}-#{choice.key}"}
                  class="queue-choice"
                  navigate={
                    ~p"/o/#{@current_scope.organization.slug}/processos/#{choice.workflow_id}?#{%{view: choice.key}}"
                  }
                >
                  {choice.label}<span class="queue-choice-note">Abrir quadro
                  <.icon name="hero-arrow-right" /></span>
                </.link>
                <button
                  :if={choice.type != "board"}
                  id={"queue-view-#{choice.workflow_id}-#{choice.key}"}
                  type="button"
                  class="queue-choice"
                  phx-click="configured-view"
                  phx-value-key={choice.id}
                  autofocus={@selected_view == choice.id}
                  popovertarget="configured-views"
                  popovertargetaction="hide"
                  aria-pressed={to_string(@selected_view == choice.id)}
                >{choice.label}</button>
              </div>
            </div>
            <.pagination
              :if={@view_discovery.pages > 1}
              id="global-view-browser"
              event="view-options-page"
              info={@view_discovery}
              nouns={~w(visualização visualizações)}
            />
          </.queue_panel>
          <.form for={@filter_form} id="request-filters" phx-submit="filter" class="queue-filters">
            <div class="queue-search">
              <.icon name="hero-magnifying-glass" />
              <.input
                field={@filter_form[:query]}
                type="search"
                label="Buscar por número ou fluxo"
                placeholder="Buscar por número ou fluxo"
                maxlength="100"
              />
            </div>
            <.input
              field={@filter_form[:stage]}
              type="select"
              label="Etapa"
              options={@stage_options}
              prompt="Todas as etapas"
            />
            <button class="btn" id="apply-filters">Filtrar</button>
          </.form>
        </div>
        <div class="queue-summary">
          <p role="status" aria-atomic="true" id="requests-count" tabindex="-1">
            <%= if @matched == 0 do %>
              <span id="tickets-empty">{if @filtering?,
                do: "Nenhuma solicitação encontrada.",
                else: "Nenhuma solicitação disponível."}</span>
            <% else %>
              <span :if={@filtering? && @matched != @total} id="filtered-count">{@matched} de </span>{@total} {if @total ==
                                                                                                                    1,
                                                                                                                  do:
                                                                                                                    "solicitação",
                                                                                                                  else:
                                                                                                                    "solicitações"}
            <% end %>
          </p>
          <button
            :if={@filtering?}
            id="clear-request-filters"
            type="button"
            phx-click={JS.push("clear-filters") |> JS.focus(to: "#requests-count")}
          >Limpar filtros</button>
        </div>
        <table
          :if={!@view && @matched > 0}
          data-results-focus="requests-count"
          id="queue-table"
          class="queue-table"
          aria-label="Solicitações"
        >
          <thead>
            <tr>
              <th scope="col">Solicitação</th><th scope="col">Etapa</th><th
                class="queue-version"
                scope="col"
              >
                Publicação
              </th>
            </tr>
          </thead>
          <tbody id="tickets" phx-update="stream">
            <tr :for={{id, ticket} <- @streams.tickets} id={id}>
              <td>
                <.link
                  id={"open-request-#{ticket.id}"}
                  navigate={record_path(@current_scope, ticket.id, @queue_context)}
                  class="queue-ticket"
                >
                  <span class="queue-meta"><span class="queue-ref">#{ticket.id}</span><span class="queue-mobile-version"> · v{ticket.workflow_version.number}</span></span>
                  <span class="queue-name">{ticket.workflow_version.definition["name"]}</span>
                </.link>
              </td>
              <td><span class="queue-stage">{stage_label(ticket)}</span></td>
              <td class="queue-version">v{ticket.workflow_version.number}</td>
            </tr>
          </tbody>
        </table>
        <div
          :if={@view && @matched > 0 && !@calendar?}
          class="table-scroll queue-configured"
          tabindex="0"
          role="region"
          aria-label={@view.label}
        >
          <table
            data-results-focus="requests-count"
            id="configured-table"
            class="queue-table"
            aria-label={@view.label}
          >
            <thead>
              <tr>
                <th scope="col">Solicitação</th><th
                  :for={column <- @columns}
                  scope="col"
                  data-currency={column[:currency]}
                >
                  {column.label}
                </th>
              </tr>
            </thead>
            <tbody id="configured-rows" phx-update="stream">
              <tr :for={{id, row} <- @streams.configured_rows} id={id}>
                <td>
                  <.link
                    id={"open-request-#{row.id}"}
                    navigate={record_path(@current_scope, row.id, @queue_context)}
                    aria-label={"Abrir solicitação #{row.id}"}
                  >#{row.id}</.link>
                </td>
                <td :for={column <- @columns} data-currency={column[:currency]}>
                  {ProjectionDisplay.cell(row, column)}
                </td>
              </tr>
            </tbody>
          </table>
        </div>
        <div
          :if={@view && @calendar? && @matched > 0}
          id="configured-calendar"
          data-results-focus="requests-count"
          phx-update="stream"
          class="queue-agenda"
        >
          <article :for={{id, row} <- @streams.configured_rows} id={id}>
            <time>{row.date || "Sem data"}</time>
            <div>
              <.link
                id={"open-request-#{row.id}"}
                navigate={record_path(@current_scope, row.id, @queue_context)}
              >Solicitação #{row.id}</.link>
              <span class="queue-stage">{row.stage_label}</span>
              <dl>
                <div :for={c <- row.cells}>
                  <dt>{c.label}</dt><dd>{ProjectionDisplay.preview(c)}</dd>
                </div>
              </dl>
            </div>
          </article>
        </div>
        <nav
          :if={@pages > 1}
          class="queue-pagination"
          data-results-focus="requests-count"
          aria-label="Páginas de solicitações"
        >
          <button
            id="previous-page"
            class="btn"
            phx-click="page"
            phx-value-page={@page - 1}
            disabled={@page == 1}
          >Anterior</button>
          <span aria-live="polite">Página {@page} de {@pages}</span>
          <button
            id="next-page"
            class="btn"
            phx-click="page"
            phx-value-page={@page + 1}
            disabled={@page == @pages}
          >Próxima</button>
        </nav>
      </section>
    </Layouts.app>
    """
  end

  defp stage_label(ticket),
    do:
      Enum.find(ticket.workflow_version.definition["stages"], &(&1["key"] == ticket.stage))[
        "label"
      ]
end
