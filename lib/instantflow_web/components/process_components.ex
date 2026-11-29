defmodule InstantflowWeb.ProcessComponents do
  @moduledoc "Reusable process block templates. Contexts and LiveViews own queries, authorization and commands."
  use InstantflowWeb, :html
  import InstantflowWeb.ProcessRoutes
  import InstantflowWeb.PaginationControls
  alias InstantflowWeb.{ProjectionDisplay, StageBoardComponents}
  alias Instantflow.Operations

  def finance_setup_block(assigns) do
    ~H"""
    <section
      :if={
        @finance_surface.can_allocate? || @finance_surface.can_create? || @finance_surface.setup_error
      }
      id="process-finance-setup"
      class="card"
    >
      <h2>Gerenciar contas</h2>
      <p :if={@finance_surface.setup_error} id="process-finance-setup-error" role="alert">
        {InstantflowWeb.RuntimeErrors.message(@finance_surface.setup_error)}
      </p>
      <details
        :if={@finance_surface.can_create?}
        id="finance-create-panel"
        phx-mounted={JS.ignore_attributes("open")}
      >
        <summary>Criar conta</summary>
        <.form
          for={@finance_account_form}
          id="process-finance-account"
          phx-submit="finance-create-account"
        >
          <.input field={@finance_account_form[:name]} label="Nome da conta" required />
          <.input
            field={@finance_account_form[:department_id]}
            type="select"
            label="Departamento"
            options={@finance_surface.departments}
            required
          />
          <button id="process-finance-create" class="btn">Criar conta</button>
        </.form>
      </details>
      <div :if={@finance_surface.can_allocate?}>
        <h3>Alocar recursos</h3>
        <.form
          :if={!@allocation_review}
          for={@finance_allocation_form}
          id="process-finance-allocation"
          phx-submit="finance-review"
          class="finance-fields"
        >
          <.input
            field={@finance_allocation_form[:account_id]}
            type="select"
            label="Conta vinculada"
            options={@finance_surface.account_options}
          />
          <.input
            field={@finance_allocation_form[:reais]}
            label="Valor (R$)"
            inputmode="decimal"
            placeholder="0,00"
            maxlength="32"
            required
          />
          <.input field={@finance_allocation_form[:reason]} label="Motivo" maxlength="2000" required />
          <button id="process-finance-review" class="btn">Revisar alocação</button>
        </.form>
        <div :if={@allocation_review} id="finance-allocation-review">
          <h4 tabindex="-1" id="allocation-review-title" phx-mounted={JS.focus()}>
            Revisar alocação
          </h4>
          <p><strong>{money(@allocation_review.cents)}</strong> para {@allocation_review.name}</p>
          <p>{@allocation_review.reason}</p>
          <button id="finance-edit" class="btn" phx-click="finance-edit">Editar</button>
          <button
            id="process-finance-allocate"
            class="btn primary"
            phx-click="finance-allocate"
            phx-value-key={@allocation_review.key}
            phx-disable-with="Registrando…"
          >Confirmar alocação</button>
        </div>
      </div>
    </section>
    """
  end

  def finance_summary_block(assigns) do
    ~H"""
    <section id="process-finance-summary" class="card">
      <h2>Saldos por conta</h2>
      <p
        :if={not is_nil(@finance_surface.setup_error) and "finance_setup" not in @blocks}
        id="process-finance-summary-error"
        role="alert"
      >
        {InstantflowWeb.RuntimeErrors.message(@finance_surface.setup_error)}
      </p>
      <p>
        {if @finance_surface.scope == "process",
          do: "Somente registros autorizados deste processo",
          else: "Saldo compartilhado da conta"}
      </p>
      <div id="process-finance-accounts" phx-update="stream">
        <article :for={{id, account} <- @streams.finance_summaries} id={id}>
          <h3>{account.name}</h3>
          <dl class="finance-balances">
            <div :if={!is_nil(account.available)} class="available">
              <dt>Disponível</dt><dd>{money(account.available)}</dd>
            </div>
            <div>
              <dt>Reservado</dt><dd>{money(account.reserved)}</dd>
            </div>
            <div>
              <dt>Gasto</dt><dd>{money(account.spent)}</dd>
            </div>
            <div :if={!is_nil(account.allocated)}>
              <dt>Alocado</dt><dd>{money(account.allocated)}</dd>
            </div>
          </dl>
        </article>
      </div>
    </section>
    """
  end

  def record_presentation_navigation(assigns) do
    ~H"""
    <div
      id="record-presentations"
      phx-update="stream"
      aria-label="Apresentação dos registros"
      class="process-view-options"
    >
      <button
        :for={{id, view} <- @streams.record_presentations}
        id={id}
        type="button"
        class={["btn", view.selected? && "primary"]}
        aria-pressed={to_string(view.selected?)}
        phx-click="record-presentation"
        phx-value-view={view.key}
      >
        {Map.fetch!(
          %{
            "table" => "Lista",
            "board" => "Quadro de Acompanhamento",
            "calendar" => "Calendário",
            "assignments" => "Atribuições"
          },
          view.type
        )}<span :if={view.disambiguate?}> · {view.view_label}</span>
      </button>
    </div>
    """
  end

  def records_block(assigns) do
    filter_values =
      [assigns.record_form[:query].value, assigns.record_form[:assigned_to].value] ++
        Enum.map(
          assigns.record_filter_options,
          &get_in(assigns.record_form.params, ["fields", &1.ref])
        )

    assigns =
      assign(assigns, :active_filter_count, Enum.count(filter_values, &(&1 not in [nil, ""])))

    list_columns = Enum.reject(assigns.record_columns, &(&1.key == "stage"))

    assigns =
      assign(assigns,
        list_columns: list_columns,
        description_column: Enum.find(list_columns, &(&1[:type] in ~w(short_text long_text))),
        list_criteria: list_criteria(assigns)
      )

    ~H"""
    <section
      id="process-records-block"
      class={
        if @record_view_type == "board",
          do: "card template-section board-panel",
          else: "process-list-panel"
      }
    >
      <div class={if @record_view_type == "board", do: "board-title-row", else: "list-heading"}>
        <h2 :if={@record_view_type == "board"}>Quadro</h2>
        <div :if={@record_view_type != "board"} class="collection-title">
          <h2>Registros</h2>
          <.collection_count
            :if={!@records_loading? && @record_total > 0}
            id="process-record-count"
            total={@record_available}
            matched={@record_total}
            nouns={~w(registro registros)}
            compact
          />
        </div>
        <.form
          :if={@can_create_record}
          for={@creation_form}
          id="create-process-record-form"
          phx-submit="record-create"
          data-case-creation
        >
          <input type="hidden" name="creation_key" value={@creation_form[:creation_key].value} />
          <button id="create-process-record" class="btn primary" phx-disable-with="Iniciando…">Iniciar registro</button>
        </.form>
      </div>
      <p :if={!@records_loading? && @record_view_options == []} id="process-record-views-empty">
        Este processo ainda não tem uma visualização de registros configurada.
      </p>
      <div class={@record_view_type == "board" && "board-tools"}>
        <.form
          :if={@record_view_options != []}
          for={@record_form}
          id="process-record-filters"
          phx-submit="record-filters"
          class={
            if @record_view_type == "board", do: "board-filter-form", else: "record-list-filters"
          }
        >
          <input type="hidden" name="record_filter[view]" value={@record_view} />
          <%= if @record_view_type == "board" do %>
            <.input
              :if={
                @stage_board.version_total > 1 or
                  (is_nil(@stage_board.version) and @stage_board.version_options != [])
              }
              field={@record_form[:version_id]}
              type="select"
              label={"Publicação do quadro (#{@stage_board.version_total} disponíveis)"}
              options={Enum.map(@stage_board.version_options, &{"Versão #{&1.number}", &1.id})}
            />
            <input
              :if={@stage_board.version_total == 1 and not is_nil(@stage_board.version)}
              type="hidden"
              name="record_filter[version_id]"
              value={@stage_board.version && @stage_board.version.id}
            />
            <nav
              :if={@stage_board.version_pages > 1}
              id="board-version-pages"
              aria-label="Páginas de versões"
            >
              <button
                id="board-versions-previous"
                type="button"
                class="btn"
                phx-click="board-versions-page"
                phx-value-page={@stage_board.version_page - 1}
                disabled={@stage_board.version_page <= 1}
              >Versões anteriores nesta lista</button>
              <span>Página {@stage_board.version_page} de {@stage_board.version_pages} · {@stage_board.version_total} versões autorizadas</span>
              <button
                id="board-versions-next"
                type="button"
                class="btn"
                phx-click="board-versions-page"
                phx-value-page={@stage_board.version_page + 1}
                disabled={@stage_board.version_page >= @stage_board.version_pages}
              >Mais versões históricas</button>
            </nav>
            <div id="board-stage-picker">
              <.input
                field={@record_form[:stage]}
                type="select"
                label="Ir para etapa"
                options={@record_stage_options}
                prompt="Todas as etapas"
              />
              <button id="filter-process-records" class="btn" type="submit">Exibir</button>
            </div>
            <details id="board-filter-details" phx-mounted={JS.ignore_attributes("open")}>
              <summary>
                <.icon name="hero-adjustments-horizontal" />
                Filtros<span class="sr-only"> desta publicação</span><span :if={
                  @active_filter_count > 0
                }> · filtros ativos ({@active_filter_count})</span>
              </summary>
              <div class="board-filter-fields">
                <.input field={@record_form[:query]} label="Buscar nesta publicação" />
                <.record_secondary_filters {assigns} />
                <button id="apply-board-filters" class="btn" type="submit">Aplicar filtros</button>
              </div>
              <p :if={@stage_board.version} id="board-loaded-count" aria-live="polite">
                {@stage_board.loaded} exibidos de {@stage_board.total} casos correspondentes · até {@stage_board.card_limit} por etapa
              </p>
              <.record_metrics {assigns} />
            </details>
          <% else %>
            <.input
              field={@record_form[:query]}
              type="search"
              label="Buscar registro"
              placeholder="Buscar registro"
            />
            <button id="filter-process-records" class="btn" type="submit">Buscar</button>
            <details id="record-list-criteria" phx-mounted={JS.ignore_attributes("open")}>
              <summary>
                Filtros<span :if={@list_criteria != []}> · {Enum.join(@list_criteria, " · ")}</span>
              </summary>
              <div>
                <.input
                  field={@record_form[:stage]}
                  type="select"
                  label="Etapa"
                  options={@record_stage_options}
                  prompt="Todas"
                />
                <.record_secondary_filters {assigns} />
                <button class="btn" type="submit">Aplicar filtros</button>
              </div>
            </details>
          <% end %>
        </.form>
        <.ticket_search :if={@record_view_type == "board"} {assigns} />
      </div>
      <.pagination
        :if={@record_views.pages > 1}
        id="record-view-browser"
        event="record-view-page"
        info={@record_views}
        nouns={~w(visualização visualizações)}
      />
      <p :if={@records_loading?} id="process-record-loading" role="status">
        Carregando registros autorizados…
      </p>
      <p
        :if={!@records_loading? && @record_urgent > 0}
        id="process-urgency-status"
        role="status"
        aria-live="polite"
      >
        {@record_urgent} {if @record_urgent == 1, do: "registro", else: "registros"} com maior urgência em aberto.
      </p>
      <.stage_board :if={@record_view_type == "board" && !@records_loading?} {assigns} />
      <div
        :if={@record_view_type != "board"}
        id="process-results"
        tabindex={if @record_total > 0, do: "0", else: "-1"}
        role="region"
        aria-label="Resultados de registros"
        class="process-table-region"
      >
        <p
          :if={
            !@records_loading? && @record_total == 0 &&
              @record_view_options != []
          }
          id="process-record-empty"
          role="status"
        >
          {if @active_filter_count > 0 or @record_form[:stage].value not in [nil, ""],
            do: "Nenhum registro corresponde aos filtros.",
            else: "Nenhum registro disponível."}
        </p>
        <table :if={@record_total > 0} class="process-record-table" aria-label="Registros do processo">
          <thead>
            <tr>
              <th scope="col">Registro</th><th scope="col">Etapa</th>
              <th :for={column <- @list_columns} scope="col" data-currency={column[:currency]}>
                {column.label}
              </th>
            </tr>
          </thead>
          <tbody id="process-records" data-results-focus="process-results" phx-update="stream">
            <tr :for={{id, row} <- @streams.process_records} id={id}>
              <td>
                <.link
                  id={"open-process-record-#{row.id}"}
                  aria-label={"Abrir registro #{row.id}"}
                  navigate={
                    InstantflowWeb.RecordNavigation.with_context(
                      ~p"/o/#{@current_scope.organization.slug}/processos/#{@workflow_id}/registros/#{row.id}",
                      @record_navigation
                    )
                  }
                >
                  #{row.id}
                </.link>
                <small :if={@record_view_type == "calendar"}>{row.date || "Sem data"}{if row.date_kind ==
                                                                                           "date",
                                                                                         do:
                                                                                           " · data civil"}</small>
                <small :if={row.assignment}>Responsável: {row.assignment}</small>
                <small :if={row.urgency}>Urgência: {row.urgency}</small>
              </td>
              <td class="record-stage">{row.stage_label}</td>
              <td
                :for={column <- @list_columns}
                data-currency={column[:currency]}
                data-description={column == @description_column}
              >
                <span class="record-field-label" aria-hidden="true">{column.label}</span>
                <span>{ProjectionDisplay.cell(row, column)}</span>
              </td>
            </tr>
          </tbody>
        </table>
      </div>
      <.page_nav
        :if={@record_view_type != "board"}
        id="process-record"
        focus="process-results"
        label="Páginas de registros"
        event="record-page"
        page={@record_page}
        pages={@record_pages}
      />
      <.record_metrics :if={@record_view_type != "board" && @record_total > 0} {assigns} />
      <p :if={@show_board_setup?} id="board-setup-guidance" class="small-text">
        <span :if={@record_views.pages > 1}>Consulte também as outras páginas de visualizações.</span>
        Para adicionar um quadro de acompanhamento, abra
        <.link navigate={~p"/o/#{@current_scope.organization.slug}/modelos"}>Modelos de fluxo</.link>
        e configure uma visualização do tipo Quadro.
      </p>
    </section>
    """
  end

  defp list_criteria(assigns) do
    form = assigns.record_form

    stage =
      Enum.find_value(assigns.record_stage_options, fn {label, key} ->
        if key == form[:stage].value, do: label
      end)

    assignment =
      %{"me" => "Minhas atribuições", "unassigned" => "Sem responsável"}[form[:assigned_to].value]

    fields =
      for filter <- assigns.record_filter_options,
          value = get_in(form.params, ["fields", filter.ref]),
          value not in [nil, ""],
          do: "#{filter.label}: #{value}"

    Enum.reject([stage, assignment | fields], &is_nil/1)
  end

  defp ticket_search(assigns) do
    ~H"""
    <details id="board-ticket-search" open={@ticket_search != ""}>
      <summary>
        <.icon name="hero-magnifying-glass" />
        Localizar registro<span class="sr-only"> em todas as publicações</span>
      </summary>
      <.form for={@ticket_search_form} id="board-ticket-search-form" phx-submit="ticket-search">
        <.input
          field={@ticket_search_form[:query]}
          label="Número ou texto em todas as publicações"
          maxlength="100"
          required
        />
        <button id="submit-ticket-search" class="btn" type="submit">Buscar</button>
        <button
          :if={@ticket_search != ""}
          id="clear-ticket-search"
          class="btn"
          type="button"
          phx-click="clear-ticket-search"
        >
          Limpar busca
        </button>
      </.form>
      <p
        :if={@ticket_search != "" and @search_results.total == 0}
        role="status"
        id="board-ticket-search-empty"
      >
        Nenhum registro encontrado nas publicações disponíveis para você.
      </p>
      <.pagination
        :if={@search_results.total > 0}
        id="ticket-search-page"
        event="ticket-search-page"
        info={@search_results}
        nouns={~w(registro registros)}
      />
      <ul id="board-ticket-matches" phx-update="stream">
        <li :for={{dom_id, match} <- @streams.ticket_matches} id={dom_id}>
          <button
            id={"locate-ticket-#{match.id}"}
            type="button"
            class="btn"
            phx-click="locate-ticket"
            phx-value-id={match.id}
            phx-value-view={match.view}
          >
            <span :if={match.title != "Registro ##{match.id}"}>#{match.id} · </span>{ProjectionDisplay.preview(
              match.title
            )}
            <span> · Versão {match.version_number} · {match.stage_label}</span>
          </button>
        </li>
      </ul>
    </details>
    """
  end

  defp record_secondary_filters(assigns) do
    ~H"""
    <.input
      :for={filter <- @record_filter_options}
      name={"record_filter[fields][#{filter.ref}]"}
      id={"record-filter-#{filter.ref}"}
      type="select"
      label={filter.label}
      options={Enum.map(filter.values, &{to_string(&1), to_string(&1)})}
      value={get_in(@record_form.params, ["fields", filter.ref])}
      prompt="Todos"
    />
    <.input
      :if={@record_assignments?}
      field={@record_form[:assigned_to]}
      type="select"
      label="Atribuição nominal"
      prompt="Todas"
      options={[{"Minhas atribuições", "me"}, {"Sem responsável", "unassigned"}]}
    />
    """
  end

  defp record_metrics(assigns) do
    ~H"""
    <p id="process-record-preview-note" class="small-text">
      Textos longos mostram até 80 caracteres. Abra o registro para ver o conteúdo completo.
    </p>
    <p :if={@record_view_type == "board" && !@records_loading?} id="process-record-count">
      {@record_total} registro(s) disponível(is)
    </p>
    """
  end

  def stage_board(assigns) do
    ~H"""
    <div
      id="process-stage-board"
      phx-hook="BoardFocus"
      data-board-fallback-id="record_filter_stage"
      data-board-card-prefix="open-process-record-"
    >
      <p :if={!@stage_board.available?} id="board-unavailable" role="status">
        Esta versão do quadro está indisponível para seu perfil. Selecione uma versão autorizada.
      </p>
      <InstantflowWeb.BoardReviewComponents.receipt_status
        :if={@stage_board.version && @stage_board.source}
        scope_key={
          Enum.join(
            [@current_scope.id, @workflow_id, @stage_board.version.id, @stage_board.source.key],
            "/"
          )
        }
      />
      <InstantflowWeb.BoardReviewComponents.review_panel
        :if={@board_review}
        ticket_id={@board_review.id}
        stage_label={@board_review.stage_label}
        fields={@board_review.fields}
        actions={@board_review.actions}
        form={@board_review.form}
        notice={@board_review.notice}
        stale?={@board_review.stale?}
        handoff={
          InstantflowWeb.ProcessBoardReview.handoff(
            @board_review.handoff,
            @current_scope,
            @workflow_id
          )
        }
      />
      <p id="board-count-change" class="sr-only" role="status" aria-atomic="true">
        {@board_count_notice}
      </p>
      <div :if={@stage_board.version}>
        <h3 id="board-version" data-version-id={@stage_board.version.id}>
          Versão {@stage_board.version.number}
          {if @stage_board.version.current?, do: "· Publicação atual", else: "· Publicação anterior"}
        </h3>
        <p :if={@stage_board.version.archived?} id="board-archived" role="status">
          Versão arquivada. Os casos estão preservados para consulta.
        </p>
        <nav
          :if={@stage_board.columns_pages > 1}
          id="board-column-pages"
          aria-label="Páginas de etapas"
        >
          <button
            id="board-columns-previous"
            class="btn"
            phx-click="board-columns-page"
            phx-value-version_id={@stage_board.version.id}
            phx-value-page={@stage_board.columns_page - 1}
            disabled={@stage_board.columns_page <= 1}
          >Etapas anteriores</button>
          <span>Etapas · Página {@stage_board.columns_page} de {@stage_board.columns_pages} · {@stage_board.stage_total} etapas</span>
          <button
            id="board-columns-next"
            class="btn"
            phx-click="board-columns-page"
            phx-value-version_id={@stage_board.version.id}
            phx-value-page={@stage_board.columns_page + 1}
            disabled={@stage_board.columns_page >= @stage_board.columns_pages}
          >Próximas etapas</button>
        </nav>
        <p :if={@board_columns == []} role="status">
          Etapa indisponível nesta versão. Escolha outra etapa para consultar o quadro.
        </p>
        <div
          :if={@board_columns != []}
          id="stage-board-scroll"
          class="stage-board-scroll"
          tabindex={if length(@board_columns) > 1, do: "0"}
          role="region"
          aria-label="Casos por etapa"
        >
          <div id="stage-board-columns" class="stage-board-columns">
            <section
              :for={column <- @board_columns}
              id={"board-column-#{column.id}"}
              class="stage-board-column"
              data-stage-tone={StageBoardComponents.stage_tone(column.id)}
              data-board-stage={column.id}
              aria-labelledby={"board-heading-#{column.id}"}
            >
              <header class="board-stage-header">
                <div class="board-stage-title">
                  <h4
                    id={"board-heading-#{column.id}"}
                    tabindex="-1"
                    aria-describedby={"board-count-#{column.id}"}
                  >
                    <%= if @record_form[:stage].value == column.id do %>
                      <span
                        id={"board-selected-#{column.id}"}
                        tabindex="-1"
                        aria-describedby={"board-count-#{column.id}"}
                        phx-mounted={JS.focus()}
                      >
                        {column.label}
                      </span>
                    <% else %>
                      {column.label}
                    <% end %>
                  </h4>
                  <span aria-hidden="true" class="board-stage-count">{column.total}</span>
                </div>
                <div class="board-stage-meta">
                  <p id={"board-count-#{column.id}"} class="board-stage-progress">
                    <span :if={column.initial? || column.terminal?}>{if column.initial?,
                      do: "Inicial "}{if column.terminal?, do: "Final"}</span><span class="sr-only">
                      <%= if column.initial? || column.terminal? do %>
                        ·
                      <% end %>
                      {column.loaded} exibidos de {column.total} correspondentes
                    </span>
                    <span :if={column.total > column.loaded} aria-hidden="true">
                      {if column.initial? || column.terminal?, do: " · "}{column.loaded} de {column.total}
                    </span>
                  </p>
                  <.link
                    class="board-flow-link"
                    id={"board-flow-#{column.id}"}
                    aria-label={"Ver caminhos da etapa #{column.label}"}
                    navigate={
                      InstantflowWeb.RecordNavigation.with_context(
                        ~p"/o/#{@current_scope.organization.slug}/processos/#{@workflow_id}/quadros/#{@record_view}/versoes/#{@stage_board.version.id}/etapas/#{column.id}/fluxo",
                        @record_navigation
                      )
                    }
                  ><.icon name="hero-share" /><span>Caminhos</span></.link>
                </div>
              </header>
              <p :if={column.total == 0} id={"board-empty-#{column.id}"} class="board-column-empty">
                Nenhum caso correspondente nesta etapa.
              </p>
              <div id={"board-cards-#{column.id}"} class="board-card-stack" phx-update="stream">
                <article
                  :for={{id, row} <- @streams[column.stream]}
                  id={id}
                  class="stage-board-card"
                  data-board-ticket={if row.actionable?, do: row.id}
                  draggable={if row.draggable?, do: "true"}
                >
                  <StageBoardComponents.card_heading
                    heading="h5"
                    link_id={"open-process-record-#{row.id}"}
                    ticket_id={row.id}
                    title={ProjectionDisplay.preview(row.title)}
                    actionable?={row.actionable?}
                    navigate={
                      InstantflowWeb.RecordNavigation.with_context(
                        ~p"/o/#{@current_scope.organization.slug}/processos/#{@workflow_id}/registros/#{row.id}",
                        Map.put(@record_navigation, "focus_ticket", row.id)
                      )
                    }
                  />
                  <div :if={row.assignment || row.urgency} class="board-card-tags">
                    <span :if={row.assignment}><.icon name="hero-users" /><span class="sr-only">Responsável: </span>{row.assignment}</span>
                    <span :if={row.urgency}>Urgência: {row.urgency}</span>
                  </div>
                  <dl :if={board_card_details(row) != []} class="board-card-fields">
                    <div :for={cell <- board_card_details(row)}>
                      <dt>{cell.label}</dt><dd>
                        {ProjectionDisplay.preview(cell)}
                      </dd>
                    </div>
                  </dl>
                </article>
              </div>
              <nav
                :if={column.pages > 1}
                id={"board-pagination-#{column.id}"}
                aria-label={"Casos em #{column.label}"}
              >
                <button
                  id={"board-previous-#{column.id}"}
                  class="btn"
                  phx-click="board-card-page"
                  phx-value-stage={column.id}
                  phx-value-version_id={@stage_board.version.id}
                  phx-value-page={column.page - 1}
                  disabled={column.page <= 1}
                >Anterior</button>
                <span>{column.page} / {column.pages}</span>
                <button
                  id={"board-next-#{column.id}"}
                  class="btn"
                  phx-click="board-card-page"
                  phx-value-stage={column.id}
                  phx-value-version_id={@stage_board.version.id}
                  phx-value-page={column.page + 1}
                  disabled={column.page >= column.pages}
                >Próxima</button>
              </nav>
            </section>
          </div>
        </div>
      </div>
    </div>
    """
  end

  defp board_card_details(row) do
    row.cells
    |> Enum.reject(&(&1.key == "stage" or &1.value in [nil, "", row.title]))
    |> Enum.take(2)
  end

  attr :id, :string, required: true
  attr :kind, :string, required: true
  attr :info, :map, required: true
  attr :label, :string, required: true
  attr :form, Phoenix.HTML.Form, required: true

  def operational_controls(assigns) do
    ~H"""
    <.form
      for={@form}
      id={@id <> "-filters"}
      phx-submit="operational-filter"
      phx-value-kind={@kind}
      class="operations-form"
    >
      <.input field={@form[:query]} id={@id <> "-query"} label={@label} maxlength="100" />
      <button id={@id <> "-filter"} class="btn">Buscar</button>
    </.form>
    <.pagination event="operational-page" id={@id} kind={@kind} info={@info} />
    """
  end

  def catalog_block(assigns) do
    ~H"""
    <details
      id="menu-setup"
      class="card"
      open={map_size(@product_catalog) == 0 || @product_id != nil}
    >
      <summary>
        <strong>Preparar {@labels["catalog"]} e {@labels["resources"]}</strong>
      </summary>
      <p>
        Cadastre nome, preço e destino antes do atendimento. Desativar retira o produto de novos pedidos; o histórico é preservado.
      </p>
      <.form
        for={@product_form}
        id="product-form"
        phx-submit="save-product"
        class="operations-form"
      >
        <.input field={@product_form[:name]} label="Produto" required maxlength="120" />
        <.input field={@product_form[:category]} label="Categoria" required maxlength="80" />
        <.input
          field={@product_form[:price]}
          label="Preço em reais"
          placeholder="25,50"
          required
          inputmode="decimal"
        />
        <.input
          field={@product_form[:destination]}
          label={@labels["destination"]}
          placeholder="Informe o destino"
          required
          maxlength="80"
        />
        <.input field={@product_form[:active]} type="checkbox" label="Disponível para pedidos" />
        <button id="save-product" class="btn primary" phx-disable-with="Salvando…">{if @product_id,
          do: "Salvar alterações",
          else: "Cadastrar produto"}</button>
        <button
          :if={@product_id}
          id="new-product"
          type="button"
          class="btn"
          phx-click="new-product"
        >Novo produto</button>
      </.form>
      <.operational_controls
        id="catalog-setup"
        kind="products"
        form={@product_search_form}
        info={@read_pages.products}
        label={"Buscar em todo o catálogo: #{@labels["catalog"]}"}
      />
      <div id="menu-products" phx-update="stream" class="operations-menu">
        <div :for={{id, product} <- @streams.products} id={id} class="operations-product">
          <strong>{product.name}</strong><span>{money(product.price)} · {product.category} · {product.destination}</span>
          <span :if={!product.active}>Indisponível</span><button
            id={"edit-product-#{product.id}"}
            class="btn"
            phx-click="edit-product"
            phx-value-id={product.id}
          >Editar</button>
        </div>
      </div>
    </details>
    """
  end

  def resources_block(assigns) do
    ~H"""
    <section class="card template-section">
      <h2>{@labels["resources"]}</h2>
      <.form
        :if={@can_configure}
        for={@resource_form}
        id="resource-form"
        phx-submit="add-resource"
        class="operations-form"
      >
        <.input
          field={@resource_form[:name]}
          label={"Número ou nome: #{@labels["resource"]}"}
          placeholder={@labels["resource"]}
          required
          maxlength="80"
        />
        <button id="add-resource" class="btn" phx-disable-with="Cadastrando…">Cadastrar {@labels[
          "resource"
        ]}</button>
      </.form>
      <.operational_controls
        id="resource-browser"
        kind="resources"
        form={@resource_search_form}
        info={@read_pages.resources}
        label={"Buscar #{@labels["resources"]}"}
      />
      <div id="service-resources" phx-update="stream" class="operations-tables">
        <div :for={{id, resource} <- @streams.resources} id={id} class="operations-table">
          <strong>{resource.name}</strong>
          <.link
            :if={resource.session}
            id={"open-resource-#{resource.id}"}
            patch={session_path(@current_scope, @workflow_id, @pages, resource.session.id)}
            class="btn primary"
          >Atendimento #{resource.session.id} · {Instantflow.Operations.actor_name(resource.session)}</.link>
          <span :if={!resource.session}>Livre</span>
        </div>
      </div>
      <.form
        :if={@can_operate}
        for={@open_form}
        id="open-visit-form"
        phx-submit="open-visit"
        class="operations-form"
      >
        <.input
          field={@open_form[:resource_id]}
          type="select"
          label={"#{@labels["resource"]} disponível"}
          options={@resource_options}
          prompt="Selecione"
          required
        />
        <.input
          field={@open_form[:responsible_actor]}
          label={@labels["actor"]}
          required
          maxlength="120"
        />
        <.input field={@open_form[:business_date]} type="date" label="Dia operacional" required />
        <button id="open-visit" class="btn primary" phx-disable-with="Abrindo…">Abrir atendimento</button>
      </.form>
    </section>
    """
  end

  def items_block(assigns) do
    ~H"""
    <section :if={@visit.session.status == "open"} id="visit-order" class="card">
      <div>
        <header class="order-heading">
          <h2>Novo lote</h2>
          <p id="cart-total">
            Total do rascunho
            <strong>{money(
              Enum.reduce(@cart, 0, fn {_, i}, total -> total + i.quantity * i.unit_price end)
            )}</strong>
          </p>
        </header>
        <.form for={@item_form} id="add-item-form" phx-submit="add-item" class="operations-form">
          <div id="entry-catalog">
            <div
              id="product-picker"
              phx-hook="ProductPicker"
              phx-update="ignore"
              data-source="product-picker-source"
              class="product-picker"
            >
              <.input
                id="product-query"
                name="item[query]"
                value=""
                label="Produto"
                placeholder="Buscar por nome ou categoria"
                maxlength="100"
                autocomplete="off"
                role="combobox"
                aria-autocomplete="list"
                aria-expanded="false"
                aria-controls="product-suggestions"
              />
              <.input field={@item_form[:product_id]} type="hidden" label="" />
              <.input field={@item_form[:product_revision]} type="hidden" label="" />
              <ul id="product-suggestions" role="listbox" aria-label="Produtos encontrados" hidden>
              </ul>
              <p id="product-selection-status" aria-live="polite">
                Enter seleciona a primeira opção.
              </p>
            </div>
            <.pagination
              :if={@picker_page.pages > 1}
              id="catalog-items"
              info={@picker_page}
              event="picker-page"
              nouns={~w(produto produtos)}
            />
          </div>
          <.input
            field={@item_form[:quantity]}
            type="number"
            label="Quantidade"
            min="1"
            max="999"
            required
          />
          <details id="item-notes" phx-mounted={JS.ignore_attributes("open")}>
            <summary>Observações de preparo</summary>
            <.input field={@item_form[:notes]} label="Observação" maxlength="300" />
          </details>
          <button id="add-item" class="btn primary" phx-disable-with="Adicionando…">Adicionar ao lote</button>
        </.form>
        <div
          id="product-picker-source"
          phx-update="stream"
          data-query={@picker_query}
          data-pages={@picker_page.pages}
          hidden
        >
          <span
            :for={{id, product} <- @streams.picker_products}
            id={id}
            data-product-id={product.id}
            data-revision={product.revision}
            data-name={product.name}
            data-category={product.category}
            data-price={product.price}
            data-destination={product.destination}
          >{product.name}</span>
        </div>
        <details id="quick-menu-shortcuts">
          <summary>Atalhos do catálogo</summary>
          <div id="quick-menu" phx-update="stream" class="operations-tables">
            <button
              :for={{id, product} <- @streams.quick_products}
              id={id}
              class="btn operations-quick-product"
              phx-click="quick-add"
              phx-value-id={product.id}
            >
              <strong>{product.name}</strong><span>{money(product.price)} · {product.destination}</span><span>+ 1 unidade</span>
            </button>
          </div>
        </details>
        <h3 :if={map_size(@cart) > 0}>Itens ainda não enviados</h3>
        <p>
          O rascunho fica disponível nesta aba por até quatro horas após a última alteração.
        </p>
        <div id="cart-items" phx-update="stream">
          <div :for={{id, item} <- @streams.cart_items} id={id} class="operations-product">
            <strong>{item.quantity} × {item.name}</strong><span>{item.destination} · {money(
              item.quantity * item.unit_price
            )} · {item.notes}</span>
            <button
              id={"remove-#{item.id}"}
              class="btn"
              phx-click="remove-item"
              phx-value-id={item.id}
            >Remover</button>
          </div>
        </div>
        <.form
          for={@batch_form}
          id="submit-batch-form"
          phx-submit="submit-batch"
          phx-change="batch-actor"
          phx-auto-recover="ignore"
          class="operations-form"
        >
          <.input
            field={@batch_form[:responsible_actor]}
            label={"#{@labels["actor"]} deste lote"}
            required
            maxlength="120"
          />
          <button
            id="submit-batch"
            class="btn primary"
            disabled={map_size(@cart) == 0}
            phx-disable-with="Registrando…"
          >Registrar e separar por destino</button>
        </.form>
        <p>
          Registrar gera os tickets. Imprima cada destino e confirme a entrega manual. O diálogo de impressão não comprova impressão física.
        </p>
      </div>
    </section>
    """
  end

  def batches_block(assigns) do
    ~H"""
    <section class="card template-section">
      <.pagination
        event="operational-page"
        id="batch-browser"
        kind="batches"
        info={@read_pages.batches}
      />
      <div id="fulfillment-batches" phx-update="stream">
        <article :for={{id, batch} <- @streams.batches} id={id} class="operations-batch">
          <h3>
            {batch.destination} · Ticket #{batch.id} {if batch.kind == "cancellation",
              do: "— CANCELAMENTO"}
          </h3>
          <p>
            {status(batch.status)} · {@labels["actor"]}: {Instantflow.Operations.actor_name(batch)} · {Map.fetch!(
              @instant_labels,
              batch.inserted_at
            )}
          </p>
          <p :if={batch.source_id}>Cancela o ticket #{batch.source_id}: {batch.reason}</p>
          <ul>
            <li :for={line <- batch.lines}>
              {line.quantity} × {line.name} · {money(line.quantity * line.unit_price)}
              <span :if={line.notes != ""}>— {line.notes}</span>
            </li>
          </ul>
          <button
            :if={batch.status != "cancelled" && @can_operate}
            id={"print-batch-#{batch.id}"}
            class="btn"
            phx-click="print-ticket"
            phx-value-id={batch.id}
          >{if batch.print_count > 0, do: "Reimprimir ticket", else: "Imprimir ticket"}</button>
          <button
            :if={batch.status == "pending" && @visit.session.status == "open" && @can_operate}
            id={"handoff-#{batch.id}"}
            class="btn"
            phx-click="handoff"
            phx-value-id={batch.id}
            data-confirm="Confirma que este papel foi entregue ao destino correto?"
          >Confirmar entrega manual</button>
          <.form
            :if={
              batch.kind == "order" && batch.status != "cancelled" &&
                @visit.session.status == "open" && @can_operate
            }
            for={to_form(%{}, as: :cancel)}
            id={"cancel-form-#{batch.id}"}
            phx-submit="cancel-batch"
            class="operations-form"
          >
            <.input
              type="hidden"
              name="cancel[batch_id]"
              value={batch.id}
              label=""
              id={"cancel-batch-id-#{batch.id}"}
            />
            <.input
              id={"cancel-reason-#{batch.id}"}
              name="cancel[reason]"
              value=""
              label="Motivo do cancelamento do lote inteiro"
              required
              maxlength="500"
            />
            <button
              id={"cancel-#{batch.id}"}
              class="btn"
              phx-disable-with="Cancelando…"
              data-confirm="Cancelar todos os itens deste ticket? Será gerado um aviso para o destino."
            >Cancelar lote</button>
          </.form>
        </article>
      </div>
    </section>
    """
  end

  def settlement_block(assigns) do
    ~H"""
    <section class="card template-section">
      <h3 id="visit-total">Total da conta: {money(@visit.total)}</h3>
      <.form
        :if={@visit.session.status == "open" && @can_operate}
        for={@checkout_form}
        id="checkout-form"
        phx-submit="settle"
        class="operations-form"
      >
        <.input
          field={@checkout_form[:payment_method]}
          type="select"
          label="Forma de pagamento recebida"
          options={@payment_options}
          prompt="Selecione após receber"
          required
        />
        <button
          id="settle-visit"
          class="btn primary"
          phx-disable-with="Fechando…"
          data-confirm="Confirma o recebimento e o fechamento desta conta?"
        >Registrar recebimento e liberar recurso</button>
      </.form>
      <p>
        Registro manual de recebimento. Sem integração bancária, emissão fiscal, descontos ou divisão de pagamentos nesta versão.
      </p>
    </section>
    """
  end

  def daily_summary_block(assigns) do
    ~H"""
    <section id="daily-report" class="card template-section">
      <h2>Resumo e fechamento diário</h2>
      <.form for={@day_form} id="day-form" phx-submit="day" class="operations-form">
        <.input field={@day_form[:date]} type="date" label="Dia operacional" required /><button
          id="load-day"
          class="btn"
        >Consultar</button>
      </.form>
      <p>
        O dia é escolhido ao abrir o atendimento; pode continuar após a meia-noite. Vendas e recebimentos são atribuídos a esse dia operacional.
      </p>
      <p id="day-sales">
        Contas encerradas: {@report.settled_count} · Vendas: {money(@report.sales)}
      </p>
      <p id="day-payments">
        Dinheiro: {money(@report.payments["cash"])} · Cartão: {money(@report.payments["card"])} · Pix: {money(
          @report.payments["pix"]
        )}
      </p>
      <p id="day-cancellations">Valor dos pedidos cancelados: {money(@report.cancellations)}</p>
      <p id="day-open">
        Contas abertas: {@report.open_count} · Saldo: {money(@report.open_total)}
      </p>
      <p :if={@report.archived_count > 0} id="day-archived">
        Atendimentos arquivados sem quitação: {@report.archived_count} · Valor histórico: {money(
          @report.archived_total
        )}. Não compõem vendas ou recebimentos; não ocupam recursos nem impedem o fechamento.
      </p>
      <p :if={@report.closed} id="day-closed">
        Dia encerrado em {Map.fetch!(@instant_labels, @report.closed.inserted_at)}. Novos atendimentos devem usar um dia posterior.
      </p>
      <button
        :if={!@report.closed && @can_operate}
        id="close-day"
        class="btn"
        phx-click="close-day"
        data-confirm="Encerrar este dia e impedir novos lançamentos nesta data ou em datas anteriores?"
      >Encerrar dia operacional</button>
      <h3>Consumo estimado de produtos</h3><p>
        Quantidades pedidas, incluindo o histórico arquivado e excluindo cancelamentos. Não confirma entrega nem representa saldo de estoque, ingredientes ou perdas de preparo.
      </p>
      <.pagination
        event="operational-page"
        id="consumption-browser"
        kind="consumption"
        info={@read_pages.consumption}
      />
      <div id="estimated-consumption" phx-update="stream">
        <p :for={{id, row} <- @streams.consumption} id={id}>
          {row.name}: {row.quantity} unidade(s)
        </p>
      </div>
    </section>
    """
  end

  def print_block(assigns) do
    ~H"""
    <section
      :if={@print_ticket && @visit}
      id="operation-print"
      aria-label="Ticket para impressão"
    >
      <h1>{@print_ticket.destination}</h1>
      <strong :if={@print_ticket.kind == "cancellation"}>CANCELAMENTO DO TICKET #{@print_ticket.source_id}</strong>
      <strong :if={@print_ticket.copy > 1}>REIMPRESSÃO · Cópia {@print_ticket.copy}</strong>
      <p>
        {@visit.session.resource_name} · Atendimento #{@visit.session.id}<br />{@labels["actor"]}: {Instantflow.Operations.actor_name(
          @print_ticket
        )}<br />{Map.fetch!(@instant_labels, @print_ticket.inserted_at)}<br />Ticket #{@print_ticket.id}
      </p>
      <p :if={@print_ticket.reason}>{@print_ticket.reason}</p>
      <div :for={line <- @print_ticket.lines} class="print-line">
        <strong>{line.quantity} × {line.name}</strong><p :if={line.notes != ""}>{line.notes}</p>
      </div>
      <p>Conferir destino e entregar manualmente.</p>
    </section>
    """
  end

  defp money(cents), do: Operations.money(cents)
  defp status("pending"), do: "Aguardando entrega manual"
  defp status("handed"), do: "Entrega confirmada pelo operador"
  defp status("cancelled"), do: "Cancelado"
  defp status("archived"), do: "Arquivado sem confirmação de entrega"
end
