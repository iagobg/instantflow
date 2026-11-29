defmodule InstantflowWeb.ParticipantLive do
  use InstantflowWeb, :live_view
  import InstantflowWeb.FieldInput, only: [field_input: 1]
  import InstantflowWeb.PaginationControls, only: [collection_count: 1, page_nav: 1]
  alias Instantflow.WorkflowRuntime.{ParticipantBoards, ParticipantPages}
  alias InstantflowWeb.ParticipantBoardComponents, as: Board
  alias Instantflow.{Delivery, Presentation, WorkflowRuntime}
  alias InstantflowWeb.{FieldValues, ParticipantBoardReview, ParticipantEditing}

  alias InstantflowWeb.{DetailReceipt, FamilyCorrectionComponents}

  def mount(params, _, socket) do
    if connected?(socket) do
      Phoenix.PubSub.subscribe(
        Instantflow.PubSub,
        WorkflowRuntime.list_topic(socket.assigns.current_scope)
      )

      if id = number(params["id"]),
        do:
          Phoenix.PubSub.subscribe(
            Instantflow.PubSub,
            Delivery.topic(socket.assigns.current_scope.organization_id, id)
          )
    end

    {:ok,
     socket
     |> assign(
       page_title: "Participação",
       data: nil,
       correction_feedback: nil,
       forms: %{},
       drafts: %{},
       workflow_id: number(params["workflow_id"]),
       page_key: params["page_key"],
       record_id: number(params["id"]),
       record_navigation: InstantflowWeb.RecordNavigation.context(params["context"]),
       board: nil,
       filters: %{},
       match: nil,
       search_form: to_form(%{}, as: :find),
       stage_form: to_form(%{}, as: :board),
       page: 1,
       pages: 1,
       total: 0,
       command_key: Ecto.UUID.generate(),
       action_form: to_form(%{}, as: :action),
       upload_form: to_form(%{}, as: :upload)
     )
     |> ParticipantEditing.init()
     |> ParticipantBoardReview.reset()
     |> allow_upload(:document,
       accept: ~w(.pdf .png .jpg .jpeg),
       max_entries: 1,
       max_file_size: 5_242_880
     )
     |> stream(:columns, [])
     |> stream(:records, [])
     |> stream(:fields, [])
     |> stream(:documents, [])
     |> stream(:messages, [], reset: true)
     |> stream(:history, [])
     |> stream(:actions, [])}
  end

  def handle_params(params, _, socket) do
    workflow_id = number(params["workflow_id"])
    record_id = number(params["id"])

    cond do
      is_nil(workflow_id) or (params["id"] && is_nil(record_id)) ->
        {:noreply,
         redirect(socket, to: ~p"/o/#{socket.assigns.current_scope.organization.slug}/processos")}

      workflow_id != socket.assigns.workflow_id or record_id != socket.assigns.record_id ->
        # A new record gets a new mount and subscription, never retained forms
        # and data from a different URL target.
        path =
          Board.path(
            socket.assigns.current_scope,
            workflow_id,
            params["page_key"],
            Board.filters(params),
            record_id
          )

        {:noreply, push_navigate(socket, to: path)}

      true ->
        filters = Board.filters(params)

        socket =
          if params["page_key"] != socket.assigns.page_key,
            do: socket |> ParticipantEditing.leave() |> assign(:correction_feedback, nil),
            else: socket

        socket =
          if params["page_key"] != socket.assigns.page_key || filters != socket.assigns.filters,
            do: ParticipantBoardReview.reset(socket),
            else: socket

        socket =
          socket
          |> assign(
            page_key: params["page_key"],
            filters: filters,
            page: number(filters["page"]) || 1
          )
          |> load()

        socket =
          cond do
            record_id ->
              socket

            socket.assigns.board && filters["focus"] ->
              push_event(socket, "board-focus-ticket", %{id: filters["focus"]})

            filters["focus"] || filters["stage"] ->
              push_event(socket, "participant-board-focus", %{
                ticket: filters["focus"],
                stage: filters["stage"]
              })

            true ->
              socket
          end

        {:noreply, socket}
    end
  end

  def handle_info(%Phoenix.Socket.Broadcast{event: "presence_diff", topic: topic}, socket),
    do: {:noreply, ParticipantEditing.schedule(socket, topic)}

  def handle_info({:timeout, ref, :participant_peers}, socket) do
    if ref == socket.assigns.presence_refresh do
      socket = assign(socket, :presence_refresh, nil)
      {:noreply, ParticipantEditing.refresh(socket, nil, &load/1)}
    else
      {:noreply, socket}
    end
  end

  def handle_info({:timeout, ref, :participant_editing_idle}, socket) do
    if ref == socket.assigns.activity_timer,
      do: {:noreply, ParticipantEditing.stop(socket, socket.assigns.active_ref)},
      else: {:noreply, socket}
  end

  def handle_info(_, socket), do: {:noreply, load(socket)}

  def handle_event("heartbeat", _, %{assigns: %{record_id: id}} = socket) when is_integer(id),
    do: {:noreply, load_record(socket, socket.assigns.active_ref)}

  def handle_event(event, _, socket) when event in ~w(reconcile heartbeat),
    do: {:noreply, load(socket)}

  def handle_event(event, params, socket)
      when event in ~w(board-targets board-review board-review-change board-refresh-review board-cancel board-confirm board-receipt),
      do:
        InstantflowWeb.BoardRelease.handle(ParticipantBoardReview, event, params, socket, &load/1)

  def handle_event(
        "detail-receipts",
        %{"tokens" => tokens},
        %{assigns: %{record_id: id}} = socket
      )
      when is_integer(id) do
    confirmed =
      DetailReceipt.confirmed(
        socket.assigns.current_scope,
        id,
        receipt_surface(socket.assigns),
        tokens
      )

    {:reply, %{confirmed: confirmed}, load(socket)}
  end

  def handle_event("page", %{"page" => page}, socket),
    do:
      {:noreply,
       patch_board(socket, Map.put(socket.assigns.filters, "page", page))
       |> push_event("results-focus", %{id: "participant-results"})}

  def handle_event("find-participant-ticket", %{"find" => %{"query" => query}}, socket),
    do: {:noreply, patch_board(socket, Map.put(socket.assigns.filters, "query", query))}

  def handle_event("select-participant-stage", %{"board" => %{"stage" => stage}}, socket) do
    filters =
      socket.assigns.filters
      |> Map.drop(~w(focus columns_page column_pages))
      |> Map.put("stage", stage)

    {:noreply, patch_board(socket, filters)}
  end

  def handle_event(event, %{"ref" => ref, "field" => %{"value" => value}} = params, socket)
      when event in ~w(draft recover-draft) do
    case editable_field(socket, ref) do
      nil ->
        {:noreply, load(socket)}

      field ->
        observed = socket.assigns.drafts[ref] || observed_revisions(params, field, socket)
        form = to_form(params["field"], as: :field)

        # LiveView recovers every mounted form, including untouched inputs. Compare
        # the recovered value with its own rendered baseline before retaining it.
        clean? =
          (event == "recover-draft" and params["pending"] != "true" and
             params["baseline"] == baseline(field.type, value)) or
            baseline(field.type, value) == baseline(field.type, field.value)

        active? =
          event == "draft" && !clean? && socket.assigns.forms[ref].params["value"] != value

        socket = ParticipantEditing.refresh(socket, if(active?, do: ref), &load/1)
        field = editable_field(socket, ref)

        cond do
          is_nil(field) ->
            {:noreply, socket}

          clean? ->
            {:noreply, discard_draft(ParticipantEditing.stop(socket, ref), field)}

          true ->
            socket = if active?, do: ParticipantEditing.start(socket, ref), else: socket

            {:noreply, put_draft(clear_flash(socket, :info), field, observed, form)}
        end
    end
  end

  def handle_event("discard-field", %{"ref" => ref}, socket) do
    {:noreply,
     socket
     |> ParticipantEditing.stop(ref)
     |> assign(:drafts, Map.delete(socket.assigns.drafts, ref))
     |> clear_flash(:error)
     |> load()}
  end

  def handle_event("reapply-field", %{"ref" => ref} = params, socket) do
    socket = load(socket)

    with %{revision: revision} = field <- editable_field(socket, ref),
         %{} = draft <- socket.assigns.drafts[ref],
         true <- stale?(draft, field, socket.assigns.data.stage_revision),
         true <- revision == number(params["revision"]),
         true <- socket.assigns.data.stage_revision == number(params["stage_revision"]) do
      {:noreply,
       socket
       |> clear_flash(:error)
       |> put_draft(field, revisions(field, socket), socket.assigns.forms[ref])}
    else
      _ ->
        {:noreply,
         put_flash(socket, :error, "Confira os dados atuais antes de reaplicar sua correção.")}
    end
  end

  def handle_event("save", %{"ref" => ref, "field" => %{"value" => value}} = params, socket) do
    socket = DetailReceipt.settled(socket, params)

    if field = editable_field(socket, ref) do
      observed = socket.assigns.drafts[ref] || observed_revisions(params, field, socket)
      socket = put_draft(socket, field, observed, to_form(params["field"], as: :field))

      result =
        ParticipantPages.save(
          socket.assigns.current_scope,
          socket.assigns.workflow_id,
          socket.assigns.page_key,
          socket.assigns.record_id,
          field.section,
          %{field.key => FieldValues.cast(field.type, value)},
          observed,
          DetailReceipt.command_key(
            params,
            socket.assigns.current_scope,
            socket.assigns.record_id,
            receipt_surface(socket.assigns),
            {:save, ref},
            observed.command_key
          )
        )

      case result do
        {:ok, _} ->
          socket =
            socket
            |> ParticipantEditing.stop(field.ref)
            |> acknowledge_field(field, observed)
            |> clear_flash(:error)
            |> saved_feedback(field, observed.stage_revision)

          {:noreply, result(socket, result)}

        {:error, _} ->
          {:noreply, result(socket, result)}
      end
    else
      {:noreply, load(socket)}
    end
  end

  def handle_event("transition", submitted, %{assigns: %{drafts: drafts}} = socket)
      when map_size(drafts) > 0 do
    {:noreply,
     socket
     |> load()
     |> DetailReceipt.settled(submitted)
     |> put_flash(:error, "Salve ou descarte os campos pendentes antes de avançar.")}
  end

  def handle_event(
        "transition",
        submitted,
        %{
          assigns: %{
            data: %{family_correction: correction},
            uploads: %{document: %{entries: [_ | _]}}
          }
        } = socket
      )
      when not is_nil(correction) do
    {:noreply,
     socket
     |> DetailReceipt.settled(submitted)
     |> put_flash(:error, "Envie ou remova o arquivo selecionado antes de reenviar.")}
  end

  def handle_event("transition", %{"action" => params} = submitted, socket) do
    socket = DetailReceipt.settled(socket, submitted)

    result =
      ParticipantPages.transition(
        socket.assigns.current_scope,
        socket.assigns.workflow_id,
        socket.assigns.page_key,
        socket.assigns.record_id,
        params["edge"],
        number(params["revision"]),
        params["reason"],
        DetailReceipt.command_key(
          submitted,
          socket.assigns.current_scope,
          socket.assigns.record_id,
          receipt_surface(socket.assigns),
          :transition,
          socket.assigns.command_key
        ),
        params["family_instruction"]
      )

    case result do
      {:error, reason} ->
        a = socket.assigns

        message =
          InstantflowWeb.RuntimeErrors.transition(
            a.current_scope,
            a.record_id,
            params["edge"],
            reason,
            {:participant, a.workflow_id, a.page_key}
          )

        {:noreply, socket |> load() |> put_flash(:error, message)}

      {:ok, _} ->
        socket =
          if socket.assigns.data.family_correction &&
               params["edge"] == socket.assigns.data.family_correction.resubmit do
            assign(
              socket,
              :correction_feedback,
              {:sent, socket.assigns.data.stage_revision + 1,
               FamilyCorrectionComponents.sent_message(socket.assigns.data.family_correction)}
            )
          else
            socket
          end

        {:noreply, result(socket, result)}
    end
  end

  def handle_event("select-document", _, socket), do: {:noreply, socket}

  def handle_event("remove-document-selection", %{"ref" => ref}, socket) do
    if Enum.any?(socket.assigns.uploads.document.entries, &(&1.ref == ref)),
      do: {:noreply, cancel_upload(socket, :document, ref)},
      else: {:noreply, socket}
  end

  def handle_event("upload", %{"upload" => params}, socket) do
    case uploaded_entries(socket, :document) do
      {[_ | _], []} ->
        save_document(socket, params)

      {_, [_ | _]} ->
        {:noreply,
         put_flash(socket, :error, "Aguarde o carregamento do arquivo e tente novamente.")}

      {[], []} ->
        {:noreply, put_flash(socket, :error, "Selecione um arquivo para enviar.")}
    end
  end

  defp save_document(socket, params) do
    results =
      consume_uploaded_entries(socket, :document, fn %{path: path}, entry ->
        result =
          ParticipantPages.upload(
            socket.assigns.current_scope,
            socket.assigns.workflow_id,
            socket.assigns.page_key,
            socket.assigns.record_id,
            params["target"],
            entry.client_name,
            File.read!(path),
            socket.assigns.command_key
          )

        {:ok, result}
      end)

    result = List.first(results) || {:error, :invalid_file}

    socket =
      if match?({:ok, _}, result) && socket.assigns.data.family_correction,
        do:
          assign(
            socket,
            :correction_feedback,
            {:saved, socket.assigns.data.stage_revision, :document}
          ),
        else: socket

    {:noreply, result(socket, result)}
  end

  defp result(socket, {:ok, _}),
    do: socket |> clear_flash(:error) |> assign(:command_key, Ecto.UUID.generate()) |> load()

  defp result(socket, {:error, reason}),
    do: socket |> load() |> put_flash(:error, InstantflowWeb.RuntimeErrors.message(reason))

  defp saved_feedback(socket, field, stage_revision) do
    if socket.assigns.data.family_correction do
      assign(socket, :correction_feedback, {:saved, stage_revision, field.ref})
    else
      put_flash(socket, :info, "Alteração salva em #{field.label}.")
    end
  end

  defp editable_field(%{assigns: %{data: %{fields: fields}}}, ref),
    do: Enum.find(fields, &(&1.ref == ref and &1.editable?))

  defp editable_field(_, _), do: nil

  defp revisions(field, socket) do
    %{
      section_revision: field.revision,
      stage_revision: socket.assigns.data.stage_revision,
      command_key: field_command_key(socket.assigns.command_key, field.ref)
    }
  end

  defp receipt_surface(assigns), do: {:participant, assigns.workflow_id, assigns.page_key}

  defp field_command_key(seed, ref),
    do: :crypto.hash(:sha256, [seed, ref]) |> Base.url_encode64(padding: false)

  defp observed_revisions(%{"observed" => observed}, field, socket) when is_map(observed) do
    key =
      case observed["key"] do
        key when is_binary(key) and byte_size(key) in 1..128 -> key
        _ -> field_command_key(socket.assigns.command_key, field.ref)
      end

    %{
      section_revision: number(observed["section_revision"]),
      stage_revision: number(observed["stage_revision"]),
      command_key: key
    }
  end

  defp observed_revisions(_, field, socket), do: revisions(field, socket)

  defp stale?(nil, _, _), do: false

  defp stale?(observed, field, stage_revision),
    do: observed.section_revision != field.revision or observed.stage_revision != stage_revision

  defp put_draft(socket, field, observed, form) do
    socket
    |> assign(:drafts, Map.put(socket.assigns.drafts, field.ref, observed))
    |> assign(:forms, Map.put(socket.assigns.forms, field.ref, form))
    |> stream_insert(:fields, field)
  end

  defp discard_draft(socket, field) do
    socket
    |> assign(:drafts, Map.delete(socket.assigns.drafts, field.ref))
    |> assign(
      :forms,
      Map.put(socket.assigns.forms, field.ref, to_form(%{"value" => field.value}, as: :field))
    )
    |> stream_insert(:fields, field)
  end

  defp acknowledge_field(socket, saved, observed) do
    # This guarded single-field save advanced exactly one section revision and
    # preserved its sibling values. Only drafts sharing that precise base advance.
    drafts = Map.delete(socket.assigns.drafts, saved.ref)

    drafts =
      for field <- socket.assigns.data.fields,
          field.section == saved.section,
          pending = drafts[field.ref],
          pending.section_revision == observed.section_revision,
          pending.stage_revision == observed.stage_revision,
          reduce: drafts do
        acc ->
          Map.put(acc, field.ref, %{pending | section_revision: pending.section_revision + 1})
      end

    assign(socket, :drafts, drafts)
  end

  defp baseline(type, value) do
    normalized = FieldValues.cast(type, value)

    normalized =
      case {type, normalized} do
        {text, nil} when text in ~w(short_text long_text) -> ""
        {"multiple_choice", nil} -> []
        _ -> normalized
      end

    :crypto.hash(:sha256, :erlang.term_to_binary(normalized)) |> Base.url_encode64(padding: false)
  end

  defp patch_board(socket, filters) do
    a = socket.assigns

    push_patch(socket,
      to: Board.path(a.current_scope, a.workflow_id, a.page_key, Board.filters(filters))
    )
  end

  defp load(%{assigns: %{record_id: nil}} = socket) do
    a = socket.assigns
    query = a.filters["query"]

    socket =
      assign(socket,
        search_form: to_form(%{"query" => query || ""}, as: :find)
      )

    if a.filters["view"] == "list" || !Instantflow.BoardRollout.reading?() do
      data =
        ParticipantBoards.list(a.current_scope, a.workflow_id, a.page_key, a.filters)

      socket
      |> ParticipantBoardReview.reset()
      |> assign(
        board: nil,
        match: data.match,
        page_title: "Participação",
        page: data.page,
        pages: data.pages,
        total: data.total
      )
      |> stream(:columns, [], reset: true)
      |> stream(:records, data.rows, reset: true)
    else
      board = ParticipantBoards.read(a.current_scope, a.workflow_id, a.page_key, a.filters)

      socket
      |> assign(
        board:
          board
          |> Map.drop([:columns, :match])
          |> Map.put(
            :visible_stages,
            if(board.stages == [], do: [], else: Enum.map(board.columns, & &1.id))
          ),
        match: board.match,
        page_title: board.process_label || "Participação",
        total: board.total,
        stage_form: to_form(%{"stage" => a.filters["stage"] || ""}, as: :board)
      )
      |> stream(:records, [], reset: true)
      |> stream(:columns, board.columns, reset: true)
      |> ParticipantBoardReview.reconcile()
    end
  end

  defp load(socket), do: load_record(socket, nil)

  defp load_record(socket, active_ref) do
    case ParticipantPages.get(
           socket.assigns.current_scope,
           socket.assigns.workflow_id,
           socket.assigns.page_key,
           socket.assigns.record_id,
           presence: active_ref
         ) do
      {:ok, data} ->
        socket =
          if socket.assigns.data && socket.assigns.data.stage_revision != data.stage_revision,
            do: clear_flash(socket, :info),
            else: socket

        requested_page = socket.assigns.page_key
        editable = for field <- data.fields, field.editable?, do: field.ref
        drafts = Map.take(socket.assigns.drafts, editable)
        socket = ParticipantEditing.subscribe(socket, data.page_key)

        socket =
          if socket.assigns.active_ref in editable,
            do: socket,
            else: ParticipantEditing.stop(socket, socket.assigns.active_ref)

        forms =
          Map.new(data.fields, fn field ->
            form =
              if drafts[field.ref],
                do: socket.assigns.forms[field.ref],
                else: to_form(%{"value" => field.value}, as: :field)

            {field.ref, form}
          end)

        zone = socket.assigns.current_scope.organization.timezone

        cells =
          for field <- data.fields,
              field.type == "datetime",
              value <- [field.value, forms[field.ref][:value].value],
              do: {field.type, value}

        data =
          data
          |> Map.put(:datetime_labels, Presentation.datetime_labels(cells, zone))
          |> Map.put(
            :history_times,
            Instantflow.LocalTime.format_instants(Enum.map(data.history, & &1.inserted_at), zone)
          )

        socket =
          if socket.assigns.data && socket.assigns.data.uploads != data.uploads,
            do: clear_uploads(socket),
            else: socket

        socket =
          socket
          |> assign(
            data:
              Map.drop(data, [:fields, :documents, :history, :actions, :messages, :peer_fields]),
            peer_fields: data.peer_fields,
            has_actions?: data.actions != [],
            page_title: data.label,
            page_key: data.page_key,
            forms: forms,
            drafts: drafts,
            action_form: to_form(%{"revision" => data.revision}, as: :action)
          )
          |> stream(:fields, data.fields, reset: true)
          |> stream(:documents, data.documents, reset: true)
          |> stream(:messages, data.messages, reset: true)
          |> stream(:history, data.history, reset: true)
          |> stream(:actions, data.actions, reset: true)

        # Retain only the currently projected field metadata used by events.
        socket = assign(socket, :data, Map.put(socket.assigns.data, :fields, data.fields))

        if requested_page == data.page_key do
          socket
        else
          push_patch(socket,
            to:
              Board.path(
                socket.assigns.current_scope,
                data.workflow_id,
                data.page_key,
                socket.assigns.filters,
                data.id
              )
          )
        end

      _ ->
        # Redirect stops the LiveView; upload channels monitor it and clean up.
        # A synchronous cancel here can race with an already closed channel and
        # prevent the revoked view from redirecting.
        socket
        |> ParticipantEditing.leave()
        |> assign(
          data: nil,
          forms: %{},
          drafts: %{},
          action_form: to_form(%{}, as: :action),
          upload_form: to_form(%{}, as: :upload)
        )
        |> stream(:fields, [], reset: true)
        |> stream(:documents, [], reset: true)
        |> stream(:messages, [], reset: true)
        |> stream(:history, [], reset: true)
        |> stream(:actions, [], reset: true)
        |> redirect(to: ~p"/o/#{socket.assigns.current_scope.organization.slug}/processos")
    end
  end

  defp clear_uploads(socket),
    do:
      Enum.reduce(
        socket.assigns.uploads.document.entries,
        socket,
        &cancel_upload(&2, :document, &1.ref)
      )

  defp number(value) when is_integer(value) and value > 0 and value <= 9_223_372_036_854_775_807,
    do: value

  defp number(value) when is_binary(value) and byte_size(value) <= 18 do
    case Integer.parse(value) do
      {n, ""} when n > 0 -> n
      _ -> nil
    end
  end

  defp number(_), do: nil

  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      navigation={@workspace_navigation}
      unsaved={map_size(@drafts) > 0}
    >
      <InstantflowWeb.CaseCreation.confirmation :if={@record_id && @data} flash={@flash} />
      <h1>{@page_title}</h1>
      <.link
        id="participant-processes"
        navigate={~p"/o/#{@current_scope.organization.slug}/processos"}
      >Processos</.link>
      <p
        :if={@record_id && @data}
        id="detail-receipt-status"
        role="status"
        phx-hook="DetailReceipt"
        phx-update="ignore"
        data-receipt-scope={
          DetailReceipt.scope_key(@current_scope, @record_id, {:participant, @workflow_id, @page_key})
        }
      >
      </p>
      <div id="participant-connection" phx-hook="Collaboration" phx-update="ignore"></div>
      <%= if is_nil(@record_id) do %>
        <nav :if={Instantflow.BoardRollout.reading?()} aria-label="Visualização dos meus registros">
          <.link
            id="participant-board-tab"
            aria-current={if @board, do: "page"}
            patch={Board.path(@current_scope, @workflow_id, @page_key, Map.delete(@filters, "view"))}
          >Quadro</.link>
          <.link
            id="participant-list-tab"
            aria-current={unless @board, do: "page"}
            patch={
              Board.path(@current_scope, @workflow_id, @page_key, Map.put(@filters, "view", "list"))
            }
          >Lista</.link>
        </nav>
        <.form for={@search_form} id="participant-ticket-search" phx-submit="find-participant-ticket">
          <.input
            field={@search_form[:query]}
            type="search"
            label="Buscar registro por número em todas as publicações"
            maxlength="19"
          />
          <button class="btn">Buscar</button>
          <.link
            :if={@filters["query"] not in [nil, ""]}
            id="participant-clear-search"
            patch={Board.path(@current_scope, @workflow_id, @page_key, Map.delete(@filters, "query"))}
          >Limpar busca</.link>
        </.form>
        <div :if={@filters["query"] not in [nil, ""]} id="participant-search-results" role="status">
          <%= if @match do %>
            <.link
              id={"participant-match-#{@match.id}"}
              patch={Board.match_path(@current_scope, @workflow_id, @match, @filters["query"])}
            >{@match.label} · #{@match.id} · Publicação {@match.number}<span :if={@match.status}> · {@match.status}</span>
            · Ver no quadro</.link>
          <% else %>
            Nenhum registro encontrado.
          <% end %>
        </div>
        <div id="participant-board-focus" phx-hook=".ParticipantBoardFocus" phx-update="ignore"></div>
        <script :type={Phoenix.LiveView.ColocatedHook} name=".ParticipantBoardFocus">
          export default {
            mounted() {
              this.handleEvent("participant-board-focus", ({ticket, stage}) => requestAnimationFrame(() => {
                const target = ticket && document.getElementById("participant-open-" + ticket)
                const heading = stage && document.getElementById("participant-column-heading-" + stage)
                const destination = target || heading
                destination?.focus()
              }))
            }
          }
        </script>
        <%= if @board do %>
          <Board.board
            review={@review}
            review_fields={
              if @review,
                do: @review.fields,
                else: []
            }
            review_stale?={@review_stale?}
            review_notice={@review_notice}
            review_form={@review_form}
            board={@board}
            columns={@streams.columns}
            filters={@filters}
            stage_form={@stage_form}
            scope={@current_scope}
            page_key={@page_key}
            workflow_id={@workflow_id}
          />
        <% else %>
          <div
            id="participant-results"
            role="group"
            aria-label="Registros compartilhados"
            tabindex="-1"
          >
            <p :if={@total == 0} id="participant-empty" role="status">
              Nenhum registro disponível para você.
            </p>
            <.collection_count
              :if={@total > 0}
              id="participant-count"
              total={@total}
              nouns={~w(registro registros)}
            />
          </div>
          <div id="participant-records" data-results-focus="participant-results" phx-update="stream">
            <article :for={{dom_id, row} <- @streams.records} id={dom_id} class="card">
              <h2>{row.label} · #{row.id}</h2><p :if={row.status}>{row.status}</p>
              <.link
                id={"participant-open-#{row.id}"}
                navigate={Board.path(@current_scope, @workflow_id, @page_key, @filters, row.id)}
              >Abrir</.link>
            </article>
          </div>
          <.page_nav
            id="participant"
            focus="participant-results"
            label="Páginas de registros compartilhados"
            page={@page}
            pages={@pages}
            event="page"
          />
        <% end %>
      <% else %>
        <.link
          :if={@data}
          id="participant-return"
          navigate={
            if @record_navigation["source"] == "queue" do
              InstantflowWeb.RecordNavigation.return_path(
                @current_scope,
                @workflow_id,
                @record_navigation
              )
            else
              Board.path(
                @current_scope,
                @workflow_id,
                @page_key,
                Map.put(@filters, "focus", @record_id)
              )
            end
          }
        >{if @record_navigation["source"] == "queue",
          do: "Voltar às solicitações",
          else: "Voltar aos meus registros"}</.link>
        <section :if={@data} id="participant-record" class="card">
          <h2>Registro #{@record_id}</h2><p :if={@data.archived?} id="participant-archived">
            Publicação arquivada · somente leitura
          </p><p :if={@data.status} id="participant-status">
            {@data.status}
          </p>
          <p
            :if={
              @data.status &&
                match?({:sent, rev, _} when rev == @data.stage_revision, @correction_feedback)
            }
            id="participant-correction-sent"
            tabindex="-1"
            phx-mounted={JS.focus()}
            role="status"
            class="flash info"
          >
            {elem(@correction_feedback, 2)}
          </p>
          <FamilyCorrectionComponents.instructions
            :if={@data.family_correction}
            id="participant-correction"
            correction={@data.family_correction}
            ticket_id={@record_id}
          >
            <p
              :if={
                match?({:saved, rev, _} when rev == @data.stage_revision, @correction_feedback) &&
                  map_size(@drafts) == 0 && @uploads.document.entries == []
              }
              id="participant-correction-saved"
              role="status"
            >
              {FamilyCorrectionComponents.saved_message(@data.family_correction)}
            </p>
            <.action_controls {assigns} />
          </FamilyCorrectionComponents.instructions>
          <div id="participant-editing-summary" aria-live="polite">
            <p :if={MapSet.size(@peer_fields) > 0} class="presence-note">
              Há edição em outra sessão:
              <a
                :for={field <- @data.fields}
                :if={MapSet.member?(@peer_fields, field.ref)}
                href={"#participant-input-#{field.ref}"}
              >{field.label}</a>
            </p>
          </div>
          <div id="participant-fields" phx-update="stream">
            <div :for={{dom_id, field} <- @streams.fields} id={dom_id}>
              <%= if field.editable? do %>
                <% draft = @drafts[field.ref] %>
                <% conflict? = stale?(draft, field, @data.stage_revision) %>
                <.form
                  for={@forms[field.ref]}
                  id={"participant-field-#{field.ref}"}
                  phx-change="draft"
                  phx-auto-recover="recover-draft"
                  phx-submit="save"
                >
                  <input type="hidden" name="ref" value={field.ref} />
                  <input
                    type="hidden"
                    name="detail_receipt"
                    value={
                      DetailReceipt.reference(
                        @current_scope,
                        @record_id,
                        {:participant, @workflow_id, @page_key},
                        {:save, field.ref},
                        if(draft,
                          do: draft.command_key,
                          else: field_command_key(@command_key, field.ref)
                        )
                      )
                    }
                  />
                  <input
                    type="hidden"
                    name="observed[section_revision]"
                    value={if draft, do: draft.section_revision, else: field.revision}
                  />
                  <input
                    type="hidden"
                    name="observed[stage_revision]"
                    value={if draft, do: draft.stage_revision, else: @data.stage_revision}
                  />
                  <input
                    type="hidden"
                    name="observed[key]"
                    value={
                      if draft,
                        do: draft.command_key,
                        else: field_command_key(@command_key, field.ref)
                    }
                  />
                  <input type="hidden" name="baseline" value={baseline(field.type, field.value)} />
                  <input type="hidden" name="pending" value={to_string(draft != nil)} />
                  <.field_input
                    field={@forms[field.ref][:value]}
                    id={"participant-input-#{field.ref}"}
                    label={field.label}
                    type={field.type}
                    options={field.options}
                  />
                  <p
                    :if={MapSet.member?(@peer_fields, field.ref)}
                    id={"participant-peer-#{field.ref}"}
                    class="peer-editing presence-note"
                  >
                    Outra sessão está editando este campo.
                  </p>
                  <p id={"participant-draft-status-#{field.ref}"} role="status">
                    <%= cond do %>
                      <% conflict? -> %>
                        O formulário mudou. Compare o valor salvo com seu rascunho.
                      <% draft -> %>
                        Rascunho pendente nesta aba.
                      <% @data.family_correction && @correction_feedback == {:saved, @data.stage_revision, field.ref} -> %>
                        Alteração salva.
                        <a
                          :if={map_size(@drafts) == 0}
                          href={"#participant-action-#{@data.family_correction.resubmit}"}
                        >
                          Ir para o reenvio
                        </a>
                      <% true -> %>
                        Sem alterações pendentes.
                    <% end %>
                  </p>
                  <div :if={conflict?} id={"participant-conflict-#{field.ref}"} class="conflict-panel">
                    <dl>
                      <dt>Valor salvo</dt><dd>
                        {Presentation.value(field.type, field.value, @data.datetime_labels)}
                      </dd>
                      <dt>Meu rascunho</dt><dd>
                        {Presentation.value(
                          field.type,
                          FieldValues.cast(field.type, @forms[field.ref][:value].value),
                          @data.datetime_labels
                        )}
                      </dd>
                    </dl>
                    <button
                      id={"participant-reapply-#{field.ref}"}
                      type="button"
                      class="btn"
                      phx-click="reapply-field"
                      phx-value-ref={field.ref}
                      phx-value-revision={field.revision}
                      phx-value-stage_revision={@data.stage_revision}
                    >
                      Manter meu rascunho para salvar
                    </button>
                  </div>
                  <button
                    id={"participant-save-#{field.ref}"}
                    class="btn"
                    disabled={conflict?}
                    data-authoritative
                    data-blocked={to_string(conflict?)}
                    phx-disable-with="Salvando…"
                  >Salvar</button>
                  <button
                    :if={draft}
                    id={"participant-discard-#{field.ref}"}
                    type="button"
                    class="btn"
                    phx-click="discard-field"
                    phx-value-ref={field.ref}
                  >
                    Descartar meu rascunho
                  </button>
                </.form>
              <% else %>
                <p>
                  {field.label}: {Presentation.value(field.type, field.value, @data.datetime_labels)}
                </p>
              <% end %>
            </div>
          </div>
          <.form
            :if={@data.uploads != []}
            for={@upload_form}
            id="participant-upload"
            phx-change="select-document"
            phx-submit="upload"
          >
            <.input
              field={@upload_form[:target]}
              type="select"
              label="Documento"
              options={@data.uploads}
            />
            <.live_file_input upload={@uploads.document} />
            <button
              :for={entry <- @uploads.document.entries}
              :if={@data.family_correction}
              type="button"
              class="btn"
              id={"participant-remove-file-#{entry.ref}"}
              phx-click="remove-document-selection"
              phx-value-ref={entry.ref}
            >Remover seleção</button>
            <button
              id="participant-upload-submit"
              disabled={@uploads.document.entries == []}
              class="btn"
              data-authoritative
              phx-disable-with="Enviando…"
            >Enviar documento</button>
          </.form>
          <p
            :if={
              @data.family_correction &&
                @correction_feedback == {:saved, @data.stage_revision, :document} &&
                @uploads.document.entries == []
            }
            id="participant-document-saved"
            role="status"
          >
            Documento anexado.
            <a
              :if={map_size(@drafts) == 0}
              href={"#participant-action-#{@data.family_correction.resubmit}"}
            >Ir para o reenvio</a>
          </p>
          <div id="participant-documents" phx-update="stream">
            <article :for={{dom_id, doc} <- @streams.documents} id={dom_id}>
              <span>{doc.filename} · {Presentation.document_status(doc.status)}</span>
              <p :if={doc.status == "quarantined"}>{Presentation.quarantine(false)}</p>
              <.link
                :if={doc.status == "ready"}
                id={"participant-download-#{doc.id}"}
                href={~p"/o/#{@current_scope.organization.slug}/documentos/#{doc.object_key}"}
              >Baixar</.link>
            </article>
          </div>
          <.action_controls :if={!@data.family_correction} {assigns} />
          <div id="participant-messages" phx-update="stream">
            <article :for={{dom_id, message} <- @streams.messages} id={dom_id}>
              <h3>{message.label}</h3><p>Simulação · {Presentation.message_status(message.status)}</p>
              <dl>
                <div :for={field <- message.display_content}>
                  <dt>{field.label}</dt><dd>{field.value}</dd>
                </div>
              </dl>
            </article>
          </div>
          <div id="participant-history" phx-update="stream">
            <p :for={{dom_id, event} <- @streams.history} id={dom_id}>
              {event.label} · {@data.history_times[event.inserted_at]}
            </p>
          </div>
        </section>
      <% end %>
    </Layouts.app>
    """
  end

  defp action_controls(assigns) do
    assigns =
      assign(
        assigns,
        :pending_file?,
        assigns.data.family_correction != nil && assigns.uploads.document.entries != []
      )

    ~H"""
    <p :if={map_size(@drafts) > 0} id="participant-actions-pending" role="status">
      Salve ou descarte os campos pendentes antes de avançar.
    </p>
    <p :if={@pending_file?} id="participant-file-pending" role="status">
      Envie ou remova o arquivo selecionado antes de reenviar.
    </p>
    <fieldset
      :if={@has_actions?}
      id="participant-action-controls"
      disabled={map_size(@drafts) > 0 || @pending_file?}
    >
      <legend class={if @data.family_correction, do: "sr-only"}>Ações da etapa</legend>
      <div id="participant-actions" phx-update="stream">
        <.form
          :for={{dom_id, action} <- @streams.actions}
          for={@action_form}
          id={dom_id}
          phx-submit="transition"
        >
          <input type="hidden" name="action[edge]" value={action.id} />
          <input
            type="hidden"
            name="detail_receipt"
            value={
              DetailReceipt.reference(
                @current_scope,
                @record_id,
                {:participant, @workflow_id, @page_key},
                :transition,
                @command_key
              )
            }
          />
          <input type="hidden" name="action[revision]" value={@data.revision} />
          <.input
            :if={action.reason?}
            id={"participant-action-reason-#{action.id}"}
            field={@action_form[:reason]}
            label={if action.family_instruction?, do: "Motivo interno (obrigatório)", else: "Motivo"}
          />
          <.input
            :if={action.family_instruction?}
            type="textarea"
            id={"participant-family-instruction-#{action.id}"}
            field={@action_form[:family_instruction]}
            label="Orientação para a família (obrigatória)"
            required
            maxlength="2000"
          />
          <button
            id={"participant-action-#{action.id}"}
            class={[
              "btn",
              @data.family_correction && action.id == @data.family_correction.resubmit && "primary"
            ]}
            data-authoritative
            phx-disable-with="Confirmando…"
          >{action.label}</button>
        </.form>
      </div>
    </fieldset>
    """
  end
end
