defmodule InstantflowWeb.ParticipantBoardComponents do
  use InstantflowWeb, :html
  alias InstantflowWeb.RecordNavigation

  def filters(params) do
    result = RecordNavigation.filters(params)
    result = if params["view"] == "list", do: Map.put(result, "view", "list"), else: result

    case params["focus"] do
      id when is_binary(id) and byte_size(id) in 1..18 -> Map.put(result, "focus", id)
      _ -> result
    end
  end

  def path(scope, workflow_id, key, filters, id \\ nil) do
    base =
      if id,
        do:
          ~p"/o/#{scope.organization.slug}/processos/#{workflow_id}/participacao/#{key}/registros/#{id}",
        else: ~p"/o/#{scope.organization.slug}/processos/#{workflow_id}/participacao/#{key}"

    if filters == %{}, do: base, else: base <> "?" <> Plug.Conn.Query.encode(filters)
  end

  def board(assigns) do
    ~H"""
    <section
      id="participant-board"
      aria-label="Quadro dos meus registros"
      phx-hook="BoardFocus"
      data-board-card-prefix="participant-open-"
      data-board-fallback-id="participant-count"
    >
      <InstantflowWeb.BoardReviewComponents.receipt_status
        :if={@board.version}
        scope_key={"participant/#{@scope.id}/#{@workflow_id}/#{@board.version.id}/#{@page_key}"}
      />
      <p id="participant-count" tabindex="-1">
        {@board.total} registro(s) disponível(is)<span :if={@board.version}> na publicação {@board.version.number}</span>
        <span :if={@board.matching != @board.total}> · {@board.matching} na etapa selecionada</span>
      </p>
      <p :if={@board.version && @board.version.archived?}>Publicação arquivada · somente leitura</p>
      <details
        :if={
          @board.versions != [] &&
            (length(@board.versions) > 1 || @board.version_pages > 1 || !@board.version ||
               length(hd(@board.versions).surfaces) > 1)
        }
        id="participant-publications"
      >
        <summary>Publicações com registros disponíveis ({@board.version_total})</summary>
        <nav aria-label="Publicações com registros disponíveis">
          <div :for={version <- @board.versions} id={"participant-version-#{version.id}"}>
            <.link
              :for={surface <- version.surfaces}
              id={"participant-publication-#{version.id}-#{surface.key}"}
              aria-current={
                if @board.version && @board.version.id == version.id && surface.key == @page_key,
                  do: "page"
              }
              patch={
                path(
                  @scope,
                  @workflow_id,
                  surface.key,
                  Map.take(@filters, ["query"]) |> Map.put("version_id", version.id)
                )
              }
            >Publicação {version.number} · {surface.label}</.link>
          </div>
          <.link
            :if={@board.version_page > 1}
            patch={
              path(@scope, @workflow_id, @page_key, %{"version_page" => @board.version_page - 1})
            }
          >Publicações anteriores</.link>
          <.link
            :if={@board.version_page < @board.version_pages}
            patch={
              path(@scope, @workflow_id, @page_key, %{"version_page" => @board.version_page + 1})
            }
          >Outras publicações</.link>
        </nav>
      </details>
      <.form
        :if={@board.stages != []}
        for={@stage_form}
        id="participant-stage-picker"
        phx-submit="select-participant-stage"
      >
        <.input
          type="select"
          field={@stage_form[:stage]}
          label="Ir para etapa"
          options={[
            {"Todas as etapas com registros", ""}
            | Enum.map(@board.stages, &{"#{&1.label} (#{&1.total})", &1.id})
          ]}
        />
        <button class="btn">Mostrar</button>
      </.form>
      <p :if={@board.matching == 0} id="participant-board-empty">
        Nenhum registro disponível nesta seleção.
      </p>
      <InstantflowWeb.BoardReviewComponents.review_panel
        :if={@review}
        ticket_id={@review.id}
        stage_label={@review.stage_label}
        fields={@review_fields}
        actions={@review.actions}
        form={@review_form}
        stale?={@review_stale?}
        notice={@review_notice}
      />
      <div class="stage-board-scroll" id="stage-board-scroll">
        <div id="stage-board-columns" class="stage-board-columns" phx-update="stream">
          <section
            :for={{dom_id, column} <- @columns}
            id={dom_id}
            class="stage-board-column"
            data-board-stage={if @board.stages != [], do: column.id}
          >
            <h3 tabindex="-1" id={"participant-column-heading-#{column.id}"}>
              {column.label} ({column.total})
            </h3>
            <article
              :for={id <- column.ids}
              id={"participant-card-#{id}"}
              class="stage-board-card"
              data-board-ticket={if @board.actions[id], do: id}
              draggable={if @board.actions[id] && @board.actions[id].draggable?, do: "true"}
            >
              <h4>
                <.link
                  id={"participant-open-#{id}"}
                  navigate={
                    path(
                      @scope,
                      @workflow_id,
                      @page_key,
                      Map.put(@filters, "version_id", @board.version.id),
                      id
                    )
                  }
                >{@board.label} · #{id}</.link>
              </h4>
              <button
                :if={@board.actions[id]}
                id={"board-action-#{id}"}
                class="btn"
                phx-click="board-review"
                phx-value-id={id}
                aria-label={"Ações do registro #{id}"}
                aria-controls="board-review-panel"
              >Ações</button>
            </article>
            <nav :if={column.pages > 1} aria-label={"Registros em " <> column.label}>
              <.link
                :if={column.page > 1}
                id={"participant-previous-#{column.id}"}
                patch={column_path(assigns, column, column.page - 1)}
              >Anterior</.link>
              <span>{column.page} / {column.pages}</span>
              <.link
                :if={column.page < column.pages}
                id={"participant-next-#{column.id}"}
                patch={column_path(assigns, column, column.page + 1)}
              >Próxima</.link>
            </nav>
          </section>
        </div>
      </div>
      <nav :if={@board.column_pages > 1} aria-label="Grupos de etapas">
        <.link
          :if={@board.column_page > 1}
          patch={
            path(
              @scope,
              @workflow_id,
              @page_key,
              Map.put(@filters, "columns_page", @board.column_page - 1)
            )
          }
        >Etapas anteriores</.link>
        <span>{@board.column_page} / {@board.column_pages}</span>
        <.link
          :if={@board.column_page < @board.column_pages}
          patch={
            path(
              @scope,
              @workflow_id,
              @page_key,
              Map.put(@filters, "columns_page", @board.column_page + 1)
            )
          }
        >Próximas etapas</.link>
      </nav>
    </section>
    """
  end

  defp column_path(assigns, column, page) do
    filters =
      assigns.filters |> Map.put("version_id", assigns.board.version.id) |> Map.delete("focus")

    path(
      assigns.scope,
      assigns.workflow_id,
      assigns.page_key,
      Map.update(filters, "column_pages", %{column.id => page}, &Map.put(&1, column.id, page))
    )
  end

  def match_path(scope, workflow_id, match, query) do
    stage = match.stage || "records"

    filters = %{
      "version_id" => match.version_id,
      "column_pages" => %{stage => match.card_page},
      "focus" => match.id,
      "query" => query
    }

    filters = if match.stage, do: Map.put(filters, "stage", stage), else: filters
    path(scope, workflow_id, match.page_key, filters)
  end
end
