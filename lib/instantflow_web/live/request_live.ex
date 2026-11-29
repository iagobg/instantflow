defmodule InstantflowWeb.RequestLive do
  use InstantflowWeb, :live_view
  alias Instantflow.{Delivery, WorkflowRuntime}
  alias Instantflow.Collaboration.{Editor, Presence}
  alias Instantflow.WorkflowRuntime.RecordProjection
  import InstantflowWeb.FieldInput, only: [field_input: 1]
  alias Instantflow.Presentation
  alias InstantflowWeb.{DetailReceipt, RuntimeErrors}

  def mount(%{"id" => raw_id} = params, session, socket) do
    socket =
      assign(
        socket,
        :record_navigation,
        InstantflowWeb.RecordNavigation.context(params["context"])
      )

    id =
      case Integer.parse(raw_id) do
        {n, ""} when n > 0 and n < 9_223_372_036_854_775_807 -> n
        _ -> nil
      end

    case Instantflow.WorkflowRuntime.ParticipantPages.route(socket.assigns.current_scope, id) do
      {:participant, workflow_id, page_key} ->
        if is_nil(params["workflow_id"]) or params["workflow_id"] == to_string(workflow_id) do
          # Carry the original acknowledgement through the participant route as well.
          socket =
            if receipt = Phoenix.Flash.get(socket.assigns.flash, :case_creation),
              do: put_flash(socket, :case_creation, receipt),
              else: socket

          {:ok,
           push_navigate(socket,
             to:
               InstantflowWeb.RecordNavigation.with_context(
                 ~p"/o/#{socket.assigns.current_scope.organization.slug}/processos/#{workflow_id}/participacao/#{page_key}/registros/#{id}",
                 socket.assigns.record_navigation
               )
           )}
        else
          unavailable(socket)
        end

      :denied ->
        unavailable(socket)

      :default ->
        mount_staff(params, session, socket)
    end
  end

  defp mount_staff(%{"id" => raw_id} = params, _session, socket) do
    workflow_id =
      case Integer.parse(params["workflow_id"] || "") do
        {value, ""} -> value
        _ -> nil
      end

    case Integer.parse(raw_id) do
      {id, ""} when id > 0 and id < 9_223_372_036_854_775_807 ->
        if connected?(socket) do
          Phoenix.PubSub.subscribe(
            Instantflow.PubSub,
            Delivery.topic(socket.assigns.current_scope.organization_id, id)
          )

          Phoenix.PubSub.subscribe(
            Instantflow.PubSub,
            Presence.topic(socket.assigns.current_scope.organization_id, id)
          )
        end

        case RecordProjection.load(socket.assigns.current_scope, id) do
          {:ok, %{data: data} = projection}
          when is_nil(workflow_id) or data.ticket.workflow_id == workflow_id ->
            {:ok,
             socket
             |> assign(
               page_title: "Solicitação ##{id}",
               editors: %{},
               recovered_saves: %{},
               dirty: false,
               stale: false,
               active_section: nil,
               activity_timer: nil,
               review_revision: data.ticket.revision,
               action_key: Ecto.UUID.generate(),
               selected_edge: nil,
               reason: to_form(%{}, as: :action),
               assignment_form: to_form(%{}, as: :assignment),
               upload_form: to_form(%{}, as: :upload)
             )
             |> allow_upload(:private_document,
               accept: ~w(.pdf .png .jpg .jpeg),
               max_entries: 1,
               max_file_size: 5_242_880
             )
             |> load(projection)}

          _ ->
            unavailable(socket)
        end

      _ ->
        unavailable(socket)
    end
  end

  def handle_event("detail-receipts", %{"tokens" => tokens}, socket) do
    confirmed =
      DetailReceipt.confirmed(
        socket.assigns.current_scope,
        socket.assigns.data.ticket.id,
        :staff,
        tokens
      )

    {:noreply, socket} = refresh(socket)
    {:reply, %{confirmed: confirmed}, socket}
  end

  def handle_event("draft", %{"section" => values, "key" => key}, socket) do
    values = form_values(values)

    if key in socket.assigns.data.editable do
      definition = Enum.find(socket.assigns.data.section_definitions, &(&1["key"] == key))
      values = preserve_attachments(definition, socket.assigns.editors[key], values)
      editor = Editor.draft(socket.assigns.editors[key], values)

      changed? = editor != socket.assigns.editors[key]
      scope = socket.assigns.current_scope
      ticket_id = socket.assigns.data.ticket.id

      projection =
        if changed?,
          do: Presence.heartbeat(scope, ticket_id, key),
          else: Presence.project(scope, ticket_id)

      case projection do
        {:ok, _} ->
          socket = if changed?, do: mark_activity(socket, key), else: socket
          refresh_presence(put_editor(socket, key, editor), projection)

        _ ->
          refresh(socket)
      end
    else
      refresh(socket)
    end
  end

  def handle_event(
        "recover_draft",
        %{"section" => values, "key" => key, "observed" => observed} = params,
        socket
      ) do
    data = socket.assigns.data
    values = form_values(values)

    with true <- key in data.editable,
         {revision, ""} <- Integer.parse(observed["revision"] || ""),
         {stage_revision, ""} <- Integer.parse(observed["stage_revision"] || ""),
         command_key when is_binary(command_key) and byte_size(command_key) in 1..128 <-
           observed["key"] do
      definition = Enum.find(data.section_definitions, &(&1["key"] == key))
      section = Enum.find(data.sections, &(&1.key == key))
      recovered = baseline(definition, values)

      matches_saved? = recovered == baseline(definition, section.values)

      clean? =
        matches_saved? ||
          (params["pending"] != "true" && recovered == params["baseline"])

      if clean? do
        recovered_saves =
          if matches_saved? && revision < section.revision do
            # Only an explicit retry of a previously committed submission is redundant.
            # Ordinary unchanged forms must still validate live directory references.
            Map.put(
              socket.assigns.recovered_saves,
              key,
              {section.revision, data.ticket.stage_revision, recovered, command_key}
            )
          else
            Map.delete(socket.assigns.recovered_saves, key)
          end

        refresh(
          assign(socket,
            editors: Map.delete(socket.assigns.editors, key),
            recovered_saves: recovered_saves
          )
        )
      else
        editor = %{
          socket.assigns.editors[key]
          | values: preserve_attachments(definition, %{values: section.values}, values),
            revision: revision,
            stage_revision: stage_revision,
            key: command_key,
            dirty: true
        }

        refresh(put_editor(socket, key, editor))
      end
    else
      _ -> refresh(socket)
    end
  end

  def handle_event("save", %{"section" => values, "key" => key} = params, socket) do
    socket = DetailReceipt.settled(socket, params)
    data = socket.assigns.data
    values = form_values(values)

    if key in data.editable do
      definition = Enum.find(data.section_definitions, &(&1["key"] == key))
      values = preserve_attachments(definition, socket.assigns.editors[key], values)
      previous = socket.assigns.editors[key]
      editor = Editor.draft(previous, values)

      command = %{
        "operation" => "save_section",
        "key" =>
          DetailReceipt.command_key(
            params,
            socket.assigns.current_scope,
            data.ticket.id,
            :staff,
            {:save, key},
            editor.key
          ),
        "ticket_id" => data.ticket.id,
        "section" => key,
        "values" => cast_values(definition, values),
        "expected_stage_revision" => editor.stage_revision,
        "expected_section_revision" => editor.revision
      }

      {recovered, rest} = Map.pop(socket.assigns.recovered_saves, key)
      socket = socket |> assign(:recovered_saves, rest) |> put_editor(key, editor)

      result =
        if not previous.dirty &&
             confirmed_retry?(socket, recovered, key, previous, definition, values) do
          :unchanged
        else
          WorkflowRuntime.command(socket.assigns.current_scope, command)
        end

      case result do
        :unchanged ->
          refresh(
            socket
            |> assign(:editors, Map.delete(socket.assigns.editors, key))
            |> put_flash(:info, "O formulário já está atualizado.")
          )

        {:ok, result} ->
          # A save acknowledges only this section. Other authorized drafts survive.
          socket =
            socket
            |> stop_activity(key)
            |> assign(
              editors: Map.delete(socket.assigns.editors, key),
              review_revision:
                if(result["revision"] == data.ticket.revision + 1,
                  do: result["revision"],
                  else: socket.assigns.review_revision
                )
            )

          refresh(socket |> clear_flash(:error) |> put_flash(:info, "Formulário salvo."))

        {:error, error} ->
          failure(socket, error)
      end
    else
      refresh(socket)
    end
  end

  def handle_event("compare", %{"key" => key}, socket) do
    case socket.assigns.editors[key] do
      %{conflict: true} = editor ->
        {:noreply, put_editor(socket, key, %{editor | comparing: true})}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event(event, %{"key" => key} = params, socket)
      when event in ["reapply", "keep-saved-field"] do
    {:noreply, socket} = refresh(socket)
    data = socket.assigns.data

    with %{comparing: true, conflict: true} = editor <- socket.assigns.editors[key],
         true <- key in data.editable,
         section when not is_nil(section) <- Enum.find(data.sections, &(&1.key == key)),
         true <- params["revision"] == to_string(section.revision),
         true <- params["stage_revision"] == to_string(data.ticket.stage_revision) do
      if event == "reapply" do
        {:noreply, put_editor(socket, key, Editor.reapply(editor, section, data.ticket))}
      else
        definition = Enum.find(data.section_definitions, &(&1["key"] == key))
        field = params["field"]

        if Enum.any?(definition["fields"], &(&1["key"] == field)) do
          values = Map.put(editor.values, field, section.values[field])
          {:noreply, put_editor(socket, key, Editor.draft(editor, values))}
        else
          refresh(socket)
        end
      end
    else
      _ -> {:noreply, put_flash(socket, :error, "Confira os valores atuais antes de reaplicar.")}
    end
  end

  def handle_event("discard", %{"key" => key}, socket) do
    refresh(
      socket
      |> stop_activity(key)
      |> assign(:editors, Map.delete(socket.assigns.editors, key))
    )
  end

  def handle_event("review-transition", %{"key" => key}, socket) do
    a = socket.assigns

    if !a.dirty && !a.stale && is_nil(a.selected_edge) &&
         Enum.any?(a.data.transitions, &(&1["key"] == key)) do
      {:noreply, assign(socket, selected_edge: key, action_key: Ecto.UUID.generate())}
    else
      {:noreply, socket}
    end
  end

  def handle_event("close-transition", _, socket) do
    {:noreply, assign(socket, selected_edge: nil, reason: to_form(%{}, as: :action))}
  end

  def handle_event(
        "recover-transition-review",
        %{"review_edge" => key, "review_revision" => revision, "action" => params},
        socket
      ) do
    data = socket.assigns.data

    if to_string(data.ticket.revision) == revision &&
         Enum.any?(data.transitions, &(&1["key"] == key)) do
      {:noreply, assign(socket, selected_edge: key, reason: to_form(params, as: :action))}
    else
      {:noreply, socket}
    end
  end

  def handle_event("recover-transition-review", _, socket), do: {:noreply, socket}

  def handle_event("reason", %{"action" => params}, socket) do
    {:noreply,
     assign(socket, reason: to_form(params, as: :action), action_key: Ecto.UUID.generate())}
  end

  def handle_event("review", _, socket) do
    {:noreply,
     assign(socket,
       review_revision: socket.assigns.data.ticket.revision,
       stale: false,
       action_key: Ecto.UUID.generate()
     )}
  end

  def handle_event("transition", %{"transition" => edge, "action" => params} = submitted, socket) do
    socket = DetailReceipt.settled(socket, submitted)
    data = socket.assigns.data

    if socket.assigns.dirty or socket.assigns.stale or socket.assigns.selected_edge != edge do
      failure(socket, :conflict)
    else
      command = %{
        "operation" => "transition",
        "key" =>
          DetailReceipt.command_key(
            submitted,
            socket.assigns.current_scope,
            data.ticket.id,
            :staff,
            :transition,
            socket.assigns.action_key
          ),
        "ticket_id" => data.ticket.id,
        "transition" => edge,
        "reason" => params["reason"],
        "expected_revision" => socket.assigns.review_revision,
        "section_revisions" => Map.new(data.sections, &{&1.key, &1.revision})
      }

      command =
        if Enum.any?(data.transitions, &(&1["key"] == edge && &1["family_instruction"])) do
          Map.put(command, "family_instruction", params["family_instruction"])
        else
          command
        end

      socket = assign(socket, :reason, to_form(params, as: :action))

      case WorkflowRuntime.command(socket.assigns.current_scope, command) do
        {:ok, result} ->
          refresh(
            assign(clear_flash(socket, :error),
              reason: to_form(%{}, as: :action),
              selected_edge: nil,
              review_revision: result["revision"],
              action_key: Ecto.UUID.generate()
            )
          )

        {:error, error} ->
          {:noreply, fresh} = refresh(socket)

          {:noreply,
           put_flash(
             fresh,
             :error,
             RuntimeErrors.transition(
               socket.assigns.current_scope,
               data.ticket.id,
               edge,
               error,
               :record
             )
           )}
      end
    end
  end

  def handle_event("calculation-control", %{"id" => id, "operation" => operation}, socket) do
    run = Enum.find(socket.assigns.data.calculations, &(to_string(&1.id) == id))

    case run && operation in ~w(retry cancel) &&
           Instantflow.Calculations.control(socket.assigns.current_scope, run.id, operation) do
      {:ok, _} -> refresh(socket)
      {:error, error} -> failure(socket, error)
      _ -> failure(socket, :forbidden)
    end
  end

  def handle_event("retry", %{"id" => id}, socket) do
    message_id = integer(id)

    case message_id in socket.assigns.delivery_ids &&
           Delivery.retry(socket.assigns.current_scope, message_id) do
      {:ok, _} -> refresh(clear_flash(socket, :error))
      {:error, error} -> failure(socket, error)
      _ -> failure(socket, :forbidden)
    end
  end

  def handle_event("retry-communication", %{"id" => id}, socket) do
    if integer(id) in socket.assigns.communication_ids do
      communication_result(
        socket,
        Instantflow.Delivery.Curated.retry(socket.assigns.current_scope, integer(id))
      )
    else
      failure(socket, :forbidden)
    end
  end

  def handle_event("private-upload-change", _, socket), do: {:noreply, socket}

  def handle_event("private-upload", %{"upload" => %{"target" => target}}, socket) do
    if Enum.any?(socket.assigns.attachment_options, fn {_, ref} -> ref == target end) do
      [section, field] = String.split(target, ".")

      results =
        consume_uploaded_entries(socket, :private_document, fn %{path: path}, entry ->
          {:ok,
           Instantflow.PrivateDocuments.upload(
             socket.assigns.current_scope,
             socket.assigns.data.ticket.id,
             section,
             field,
             entry.client_name,
             File.read!(path),
             socket.assigns.action_key <> ":" <> entry.ref
           )}
        end)

      case results do
        [{:ok, document}] ->
          editor = socket.assigns.editors[section]
          editor = Editor.draft(editor, Map.put(editor.values, field, document.object_key))
          socket |> put_editor(section, editor) |> assign(:documents_before, nil) |> refresh()

        [{:error, error}] ->
          failure(socket, error)

        _ ->
          failure(socket, :invalid_file)
      end
    else
      failure(socket, :forbidden)
    end
  end

  def handle_event("review-private-document", %{"key" => key, "accept" => accept}, socket) do
    case Instantflow.PrivateDocuments.review(
           socket.assigns.current_scope,
           key,
           accept == "true",
           socket.assigns.action_key
         ) do
      {:ok, _} -> refresh(assign(socket, :action_key, Ecto.UUID.generate()))
      {:error, error} -> failure(socket, error)
    end
  end

  def handle_event("delete-private-document", %{"key" => key}, socket) do
    case Instantflow.PrivateDocuments.delete(
           socket.assigns.current_scope,
           key,
           socket.assigns.action_key
         ) do
      {:ok, _} -> refresh(assign(socket, :action_key, Ecto.UUID.generate()))
      {:error, error} -> failure(socket, error)
    end
  end

  def handle_event("older-history", _, socket) do
    case socket.assigns.history_next_cursor do
      nil -> {:noreply, socket}
      cursor -> socket |> assign(:history_before, cursor) |> refresh()
    end
  end

  def handle_event("recent-history", _, socket),
    do: socket |> assign(:history_before, nil) |> refresh()

  def handle_event("older-deliveries", _, socket) do
    case socket.assigns.deliveries_next_cursor do
      nil -> {:noreply, socket}
      cursor -> socket |> assign(:deliveries_before, cursor) |> refresh()
    end
  end

  def handle_event("recent-deliveries", _, socket),
    do: socket |> assign(:deliveries_before, nil) |> refresh()

  def handle_event("older-private-documents", _, socket) do
    case socket.assigns.documents_next_cursor do
      nil -> {:noreply, socket}
      cursor -> socket |> assign(:documents_before, cursor) |> refresh()
    end
  end

  def handle_event("recent-private-documents", _, socket),
    do: socket |> assign(:documents_before, nil) |> refresh()

  def handle_event("assign-section", %{"assignment" => p}, socket) do
    member_id =
      case Integer.parse(p["membership_id"] || "") do
        {id, ""} when id > 0 -> id
        _ -> nil
      end

    data = socket.assigns.data

    case WorkflowRuntime.command(socket.assigns.current_scope, %{
           "operation" => "assign",
           "key" => socket.assigns.action_key,
           "ticket_id" => data.ticket.id,
           "section" => p["section"],
           "membership_id" => member_id,
           "expected_revision" => socket.assigns.review_revision,
           "reason" => p["reason"]
         }) do
      {:ok, result} ->
        refresh(
          assign(socket, action_key: Ecto.UUID.generate(), review_revision: result["revision"])
        )

      {:error, error} ->
        failure(socket, error)
    end
  end

  def handle_event("refresh", _, socket), do: refresh(socket)

  def handle_event("assignment-search", %{"assignment_search" => %{"query" => query}}, socket)
      when is_binary(query),
      do: refresh(assign(socket, :assignment_query, String.slice(query, 0, 100)))

  def handle_event(
        "communication-search",
        %{"communication_search" => %{"query" => query}},
        socket
      )
      when is_binary(query),
      do: refresh(assign(socket, :communication_query, String.slice(query, 0, 100)))

  def handle_event("release-communication", %{"key" => key, "release" => params}, socket) do
    result =
      Instantflow.Delivery.Curated.release(
        socket.assigns.current_scope,
        socket.assigns.data.ticket.id,
        key,
        integer(params["recipient"]),
        socket.assigns.data.ticket.revision,
        socket.assigns.action_key
      )

    communication_result(socket, result)
  end

  def handle_event("resolve-communication", %{"id" => id, "resolution" => params}, socket) do
    communication_result(
      socket,
      Instantflow.Delivery.Curated.resolve(
        socket.assigns.current_scope,
        integer(id),
        params["outcome"],
        params["reason"]
      )
    )
  end

  def handle_event("participant-search", %{"participant_search" => %{"query" => query}}, socket)
      when is_binary(query),
      do: refresh(assign(socket, :participant_query, String.slice(query, 0, 100)))

  def handle_event(
        "participant-create",
        %{"participant" => %{"membership_id" => raw}, "relationship" => relationship},
        socket
      ) do
    participant_change(socket, "create", relationship, participant_integer(raw), 0)
  end

  def handle_event(
        "participant-state",
        %{
          "operation" => operation,
          "relationship" => relationship,
          "membership" => raw,
          "revision" => revision
        },
        socket
      ) do
    participant_change(
      socket,
      operation,
      relationship,
      participant_integer(raw),
      participant_integer(revision)
    )
  end

  def handle_event(
        "search-reference",
        %{"directory" => %{"query" => query}, "section" => section, "field" => field},
        socket
      )
      when is_binary(query) do
    queries =
      Map.put(
        Map.get(socket.assigns, :directory_queries, %{}),
        section <> "." <> field,
        String.slice(query, 0, 100)
      )

    refresh(assign(socket, :directory_queries, queries))
  end

  def handle_event("reconcile", _, socket), do: refresh(socket)

  def handle_event("heartbeat", _, socket) do
    projection =
      if socket.assigns.active_section do
        Presence.heartbeat(
          socket.assigns.current_scope,
          socket.assigns.data.ticket.id,
          socket.assigns.active_section
        )
      else
        Presence.project(socket.assigns.current_scope, socket.assigns.data.ticket.id)
      end

    refresh_presence(socket, projection)
  end

  def handle_info({:ticket_changed, organization_id, id}, socket) do
    if socket.assigns.current_scope.organization_id == organization_id and
         socket.assigns.data.ticket.id == id, do: refresh(socket), else: {:noreply, socket}
  end

  def handle_info({:timeout, timer, :editing_idle}, socket) do
    if timer == socket.assigns.activity_timer do
      {:noreply, stop_activity(socket, socket.assigns.active_section)}
    else
      {:noreply, socket}
    end
  end

  def handle_info(%Phoenix.Socket.Broadcast{event: "presence_diff"}, socket),
    do:
      refresh_presence(
        socket,
        Presence.project(socket.assigns.current_scope, socket.assigns.data.ticket.id)
      )

  def handle_info(:reconcile, socket), do: refresh(socket)
  def handle_info(:permissions_changed, socket), do: refresh(socket)

  defp failure(socket, error) do
    {:noreply, updated} = refresh(socket)
    {:noreply, updated |> clear_flash() |> put_flash(:error, RuntimeErrors.message(error))}
  end

  defp integer(value) when is_binary(value) do
    case Integer.parse(value) do
      {n, ""} when n > 0 and n < 9_223_372_036_854_775_807 -> n
      _ -> nil
    end
  end

  defp integer(_), do: nil

  defp communication_result(socket, {:ok, _}),
    do: refresh(assign(socket, action_key: Ecto.UUID.generate()))

  defp communication_result(socket, {:error, reason}),
    do: {:noreply, put_flash(socket, :error, RuntimeErrors.message(reason))}

  defp participant_integer(value) when is_binary(value) and byte_size(value) <= 19 do
    case Integer.parse(value) do
      {number, ""} when number in 1..9_223_372_036_854_775_807 -> number
      _ -> nil
    end
  end

  defp participant_integer(_), do: nil

  defp participant_change(socket, operation, relationship, member, revision) do
    case Instantflow.Participants.command(socket.assigns.current_scope, %{
           "operation" => operation,
           "relationship" => relationship,
           "membership_id" => member,
           "expected_revision" => revision,
           "ticket_id" => socket.assigns.data.ticket.id,
           "key" => socket.assigns.action_key
         }) do
      {:ok, _} -> refresh(assign(socket, :action_key, Ecto.UUID.generate()))
      {:error, reason} -> failure(socket, reason)
    end
  end

  defp refresh(socket) do
    options = [
      assignment_query: Map.get(socket.assigns, :assignment_query, ""),
      participant_query: Map.get(socket.assigns, :participant_query, ""),
      communication_query: Map.get(socket.assigns, :communication_query, ""),
      directory_queries: Map.get(socket.assigns, :directory_queries, %{}),
      documents_before: Map.get(socket.assigns, :documents_before),
      history_before: Map.get(socket.assigns, :history_before),
      deliveries_before: Map.get(socket.assigns, :deliveries_before)
    ]

    case RecordProjection.load(
           socket.assigns.current_scope,
           socket.assigns.data.ticket.id,
           options
         ) do
      {:ok, projection} ->
        {:noreply, load(socket, projection)}

      _ ->
        # Redirect stops the view and its monitored upload channels, including
        # already closed uploads. Clear protected values before leaving.
        {:noreply,
         socket
         |> stop_activity(socket.assigns.active_section)
         |> assign(
           data: nil,
           editors: %{},
           forms: %{},
           dirty: false,
           attachment_options: [],
           document_count: 0,
           delivery_ids: [],
           history_times: %{},
           history_before: nil,
           history_next_cursor: nil,
           deliveries_before: nil,
           deliveries_next_cursor: nil,
           documents_before: nil,
           documents_next_cursor: nil,
           reference_search_forms: %{},
           directory_queries: %{},
           participant_forms: %{},
           communication_forms: %{},
           communication_search: to_form(%{}, as: :communication_search),
           resolution_form: to_form(%{}, as: :resolution),
           communication_query: "",
           communication_ids: [],
           assignment_query: "",
           assignment_search: to_form(%{}, as: :assignment_search),
           participant_control_count: 0,
           participant_query: ""
         )
         |> stream(:sections, [], reset: true)
         |> stream(:private_documents, [], reset: true)
         |> stream(:communications, [], reset: true)
         |> stream(:participant_controls, [], reset: true)
         |> stream(:participant_relationships, [], reset: true)
         |> stream(:events, [], reset: true)
         |> stream(:deliveries, [], reset: true)
         |> stream(:assignments, [], reset: true)
         |> stream(:calculations, [], reset: true)
         |> redirect(to: unavailable_path(socket))}
    end
  end

  defp unavailable_path(socket) do
    case socket.assigns.record_navigation do
      %{"source" => "queue"} = context ->
        InstantflowWeb.RecordNavigation.return_path(socket.assigns.current_scope, nil, context)

      _ ->
        ~p"/o/#{socket.assigns.current_scope.organization.slug}/solicitacoes"
    end
  end

  defp unavailable(socket),
    do:
      {:ok,
       socket
       |> put_flash(:error, "Solicitação não encontrada ou sem acesso.")
       |> push_navigate(to: unavailable_path(socket))}

  defp load(socket, %{
         data: data,
         management: management,
         communications: communications,
         documents: documents,
         presence: presence
       }) do
    assignment_query = Map.get(socket.assigns, :assignment_query, "")

    editors = Editor.reconcile(socket.assigns.editors, data)
    forms = Map.new(editors, fn {key, editor} -> {key, to_form(editor.values, as: :section)} end)
    participant_query = Map.get(socket.assigns, :participant_query, "")

    participant_forms = Map.new(management.controls, &{&1.key, to_form(%{}, as: :participant)})
    communication_query = Map.get(socket.assigns, :communication_query, "")

    directory_queries = Map.get(socket.assigns, :directory_queries, %{})

    reference_search_forms =
      Map.new(data.reference_options, fn {ref, _} ->
        {ref, to_form(%{"query" => Map.get(directory_queries, ref, "")}, as: :directory)}
      end)

    attachment_options =
      for section <- data.section_definitions,
          section["key"] in data.editable,
          field <- section["fields"],
          field["type"] == "attachment",
          do: {section["label"] <> " · " <> field["label"], section["key"] <> "." <> field["key"]}

    socket =
      if attachment_options == [] do
        Enum.reduce(
          socket.assigns.uploads.private_document.entries,
          socket,
          &cancel_upload(&2, :private_document, &1.ref)
        )
      else
        socket
      end

    socket =
      if socket.assigns.selected_edge &&
           !Enum.any?(data.transitions, &(&1["key"] == socket.assigns.selected_edge)) do
        assign(socket, selected_edge: nil, reason: to_form(%{}, as: :action))
      else
        socket
      end

    documents_before = Map.get(socket.assigns, :documents_before)

    socket =
      if socket.assigns.active_section in data.editable,
        do: socket,
        else: stop_activity(socket, socket.assigns.active_section)

    socket
    |> assign(
      editing_peers: editing_peers(presence, socket.assigns.current_scope.user_id),
      attachment_options: attachment_options,
      document_count: length(documents.rows),
      documents_before: documents_before,
      documents_next_cursor: documents.next_cursor,
      data:
        Map.put(
          %{data | events: [], deliveries: []},
          :datetime_labels,
          datetime_labels(data, editors, socket.assigns.current_scope.organization.timezone)
        ),
      delivery_ids: Enum.map(data.deliveries, & &1.id),
      history_before: Map.get(socket.assigns, :history_before),
      history_next_cursor: data.history_next_cursor,
      history_times:
        Instantflow.LocalTime.format_instants(
          Enum.map(data.events, & &1.inserted_at),
          socket.assigns.current_scope.organization.timezone
        ),
      deliveries_before: Map.get(socket.assigns, :deliveries_before),
      deliveries_next_cursor: data.deliveries_next_cursor,
      assignment_search: to_form(%{"query" => assignment_query}, as: :assignment_search),
      editors: editors,
      forms: forms,
      participant_query: participant_query,
      participant_forms: participant_forms,
      communication_forms: Map.new(communications, &{&1.key, to_form(%{}, as: :release)}),
      communication_ids: for(control <- communications, control.message, do: control.message.id),
      communication_count: length(communications),
      resolution_form: to_form(%{}, as: :resolution),
      communication_search: to_form(%{"query" => communication_query}, as: :communication_search),
      participant_search_form: to_form(%{"query" => participant_query}, as: :participant_search),
      participant_control_count: length(management.controls),
      directory_queries: directory_queries,
      reference_search_forms: reference_search_forms,
      dirty: Enum.any?(editors, fn {_, e} -> e.dirty end),
      stale: data.ticket.revision != socket.assigns.review_revision
    )
    |> stream(:private_documents, documents.rows, reset: true)
    |> stream(:participant_controls, management.controls, reset: true)
    |> stream(:communications, communications, reset: true)
    |> stream(:participant_relationships, management.relationships, reset: true)
    |> stream(:assignments, data.assignments, reset: true)
    |> stream(:sections, data.sections, reset: true)
    |> stream(:events, data.events, reset: true)
    |> stream(:deliveries, data.deliveries, reset: true)
    |> stream(:calculations, data.calculations, reset: true)
  end

  defp refresh_presence(socket, {:ok, projection}) do
    data = socket.assigns.data

    if projection.authorization == data.authorization and
         projection.revision == data.ticket.revision and
         projection.version_id == data.ticket.workflow_version_id and
         projection.archived? == data.archived? and
         MapSet.new(projection.readable) == MapSet.new(data.sections, & &1.key) and
         MapSet.new(projection.editable) == MapSet.new(data.editable) do
      {:noreply,
       socket
       |> assign(
         :editing_peers,
         editing_peers(projection.editors, socket.assigns.current_scope.user_id)
       )
       # The section set is unchanged. Update rows in place so a presence patch
       # does not detach focused inputs and flush their pending debounce on blur.
       |> stream(:sections, data.sections)}
    else
      refresh(socket)
    end
  end

  defp refresh_presence(socket, _denied), do: refresh(socket)

  defp editing_peers(presence, user_id) do
    presence
    |> Enum.reject(&(&1.user_id == user_id))
    |> Enum.sort_by(&{&1.name, &1.user_id})
    |> Enum.group_by(& &1.section, & &1.name)
  end

  defp mark_activity(socket, key) do
    if socket.assigns.activity_timer, do: Process.cancel_timer(socket.assigns.activity_timer)
    timer = :erlang.start_timer(Presence.idle_timeout_ms(), self(), :editing_idle)
    assign(socket, active_section: key, activity_timer: timer)
  end

  defp stop_activity(%{assigns: %{active_section: key}} = socket, key) when not is_nil(key) do
    Presence.stop_editing(socket.assigns.current_scope, socket.assigns.data.ticket.id)
    Process.cancel_timer(socket.assigns.activity_timer)
    assign(socket, active_section: nil, activity_timer: nil)
  end

  defp stop_activity(socket, _key), do: socket

  defp put_editor(socket, key, editor) do
    editors = Map.put(socket.assigns.editors, key, editor)

    socket
    |> assign(
      editors: editors,
      dirty: Enum.any?(editors, fn {_, e} -> e.dirty end),
      forms: Map.put(socket.assigns.forms, key, to_form(editor.values, as: :section))
    )
    |> stream_insert(:sections, Enum.find(socket.assigns.data.sections, &(&1.key == key)))
  end

  defp confirmed_retry?(
         socket,
         {revision, stage_revision, digest, command_key},
         section,
         editor,
         definition,
         values
       )
       when editor.revision == revision and editor.stage_revision == stage_revision do
    scope = socket.assigns.current_scope
    id = socket.assigns.data.ticket.id

    if baseline(definition, values) == digest do
      token = DetailReceipt.reference(scope, id, :staff, {:save, section}, command_key)
      DetailReceipt.confirmed(scope, id, :staff, [token]) == [token]
    else
      false
    end
  end

  defp confirmed_retry?(_, _, _, _, _, _), do: false

  defp baseline(definition, values) do
    normalized =
      for field <- definition["fields"], field["type"] != "attachment" do
        value = InstantflowWeb.FieldValues.cast(field["type"], values[field["key"]])
        {field["key"], if(value in [nil, "", []], do: nil, else: value)}
      end

    :crypto.hash(:sha256, :erlang.term_to_binary(normalized)) |> Base.url_encode64(padding: false)
  end

  defp preserve_attachments(definition, editor, values) do
    Enum.reduce(definition["fields"], values, fn field, acc ->
      if field["type"] == "attachment",
        do: Map.put(acc, field["key"], editor.values[field["key"]]),
        else: acc
    end)
  end

  defp form_values(values),
    do: Map.reject(values, fn {key, _} -> String.starts_with?(key, "_unused_") end)

  defp cast_values(definition, values) do
    values =
      Enum.reduce(definition["fields"], values, fn field, acc ->
        if field["type"] == "multiple_choice", do: Map.put_new(acc, field["key"], []), else: acc
      end)

    Map.new(values, fn {key, value} ->
      field = Enum.find(definition["fields"], &(&1["key"] == key))

      cast = InstantflowWeb.FieldValues.cast(field && field["type"], value)

      {key, cast}
    end)
  end

  defp stage_label(data),
    do: Enum.find(data.version.definition["stages"], &(&1["key"] == data.ticket.stage))["label"]

  defp participant_status("verified"), do: "Verificado"
  defp participant_status("revoked"), do: "Revogado"
  defp participant_status(_), do: "Aguardando verificação"

  defp field_options(%{"type" => "directory_reference"} = field, data, section),
    do: [
      {"Não informado", ""} | Map.get(data.reference_options, section <> "." <> field["key"], [])
    ]

  defp field_options(field, _, _), do: Map.get(field, "options", [])

  defp datetime_labels(data, editors, zone) do
    sections = Map.new(data.sections, &{&1.key, &1.values})

    cells =
      for section <- data.section_definitions,
          field <- section["fields"],
          field["type"] == "datetime",
          values <- [sections[section["key"]], editors[section["key"]].values],
          do: {"datetime", values[field["key"]]}

    Presentation.datetime_labels(cells, zone)
  end

  defp format_field(%{"type" => "directory_reference"} = field, value, data, section) do
    ref = section <> "." <> field["key"]

    if is_nil(value) do
      "—"
    else
      get_in(data.reference_labels, [ref, value]) ||
        Enum.find_value(Map.get(data.reference_options, ref, []), "Referência indisponível", fn
          {label, ^value} -> label
          _ -> nil
        end)
    end
  end

  defp format_field(field, value, data, _),
    do: Presentation.value(field["type"], value, data.datetime_labels)

  defp same_field_value?(a, b) when a in [nil, "", []] and b in [nil, "", []], do: true
  defp same_field_value?(a, b), do: a == b
  defp delivery_kind("simulate_payment"), do: "Pagamento simulado"
  defp delivery_kind("simulate_notification"), do: "Notificação simulada"
  defp delivery_kind(_), do: "Criação de acesso simulada"

  defp decision_evidence(data, edges) do
    amount_refs = Enum.map(edges, & &1["amount_field"])
    required_refs = Enum.flat_map(edges, &(&1["required_fields"] || []))
    sections = Map.new(data.sections, &{&1.key, &1.values})

    fields =
      for section <- data.section_definitions,
          field <- section["fields"],
          ref = section["key"] <> "." <> field["key"],
          value <- [get_in(sections, [section["key"], field["key"]])],
          ref in amount_refs or ref in required_refs or
            (field["type"] != "attachment" and value not in [nil, "", []]) do
        rank =
          cond do
            ref in amount_refs -> 0
            ref in required_refs -> 1
            field["type"] in ~w(text short_text long_text) -> 2
            true -> 3
          end

        label =
          if ref in amount_refs, do: "Valor da operação", else: Presentation.read_label(field)

        {rank, label, format_field(field, value, data, section["key"]), section["key"]}
      end

    {required, context} =
      fields |> Enum.sort_by(&elem(&1, 0)) |> Enum.split_while(&(elem(&1, 0) < 2))

    required ++ Enum.take(context, max(3 - length(required), 0))
  end

  defp choose_transition(assigns) do
    ~H"""
    <button
      id={"review-#{@edge["key"]}"}
      type="button"
      class={["btn", @primary && "primary"]}
      phx-click="review-transition"
      phx-value-key={@edge["key"]}
      disabled={@blocked}
    >
      {@edge["label"]}<.icon name="hero-arrow-right" />
    </button>
    """
  end

  def render(assigns) do
    edges = assigns.data.transitions

    {forward, alternatives} =
      Enum.split_with(edges, &(&1["kind"] in ~w(forward resubmission) && !&1["resets_work"]))

    selected = Enum.find(assigns.data.transitions, &(&1["key"] == assigns.selected_edge))

    assigns =
      assign(assigns,
        forward: forward,
        alternatives: alternatives,
        selected: selected,
        evidence:
          decision_evidence(
            assigns.data,
            if(selected, do: [selected], else: edges)
          )
      )

    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      navigation={@workspace_navigation}
      unsaved={@dirty}
      guard_departure
    >
      <InstantflowWeb.CaseCreation.confirmation flash={@flash} />
      <.link
        id="record-back-process"
        navigate={
          InstantflowWeb.RecordNavigation.return_path(
            @current_scope,
            @data.ticket.workflow_id,
            @record_navigation
          )
        }
      >{if @record_navigation["source"] == "queue",
        do: "← Voltar às solicitações",
        else: "← Voltar ao processo"}</.link>
      <div class="page-heading request-heading">
        <div>
          <p class="eyebrow">{@data.version.definition["name"]} · VERSÃO {@data.version.number}</p><h1>
            Solicitação #{@data.ticket.id}
          </h1><p>Revisão {@data.ticket.revision}</p>
        </div>
      </div>
      <div id="case-editing-presence" aria-live="polite">
        <p
          :for={definition <- @data.section_definitions}
          :if={peers = @editing_peers[definition["key"]]}
          id={"editing-summary-#{definition["key"]}"}
          class="presence-note"
        >
          {Enum.join(peers, ", ")} {if length(peers) == 1, do: "está editando", else: "estão editando"}
          <.link href={"#section-heading-#{definition["key"]}"}>{definition["label"]}</.link>
        </p>
      </div>
      <section
        id="case-action-summary"
        class="card case-action-summary"
        aria-labelledby="case-action-heading"
      >
        <header class="decision-heading">
          <h2 id="case-action-heading" tabindex="-1">{stage_label(@data)}</h2>
        </header>
        <dl :if={@evidence != []} id="case-decision-evidence">
          <div :for={{rank, label, value, section} <- @evidence}>
            <dt><.link href={"#section-heading-#{section}"}>{label}</.link></dt>
            <dd class={if rank >= 2, do: "evidence-excerpt"}>{value}</dd>
          </div>
        </dl>
        <p
          :if={@dirty or @stale or @data.archived? or @data.transitions == []}
          id="case-action-status"
          role="status"
        >
          <%= cond do %>
            <% @data.archived? -> %>
              Este registro está arquivado e disponível apenas para consulta.
            <% @dirty -> %>
              Salve ou descarte os rascunhos abaixo antes de avançar.
            <% @stale -> %>
              Revise os dados atualizados e confirme a revisão antes de avançar.
            <% @data.transitions == [] -> %>
              Nenhuma ação disponível para seu perfil nesta etapa.
          <% end %>
        </p>
        <ul :if={@dirty} id="case-pending-forms">
          <li :for={{key, editor} <- @editors} :if={editor.dirty}>
            <.link href={if editor.conflict, do: "#conflict-#{key}", else: "#section-form-#{key}"}>
              {Enum.find(@data.section_definitions, &(&1["key"] == key))["label"]}
              {if editor.conflict, do: " · revisar conflito", else: " · rascunho não salvo"}
            </.link>
          </li>
        </ul>
        <.link :if={@stale} href="#review-request">Revisar dados atuais</.link>
        <nav
          :if={!@selected && @data.transitions != []}
          class="decision-actions"
          aria-label="Ações disponíveis nesta etapa"
        >
          <.choose_transition
            :for={edge <- @forward}
            edge={edge}
            primary={true}
            blocked={@dirty or @stale}
          />
          <details :if={@alternatives != []} id="other-case-actions">
            <summary>Outras ações</summary>
            <div>
              <.choose_transition
                :for={edge <- @alternatives}
                edge={edge}
                primary={false}
                blocked={@dirty or @stale}
              />
            </div>
          </details>
        </nav>
        <.form
          :if={@data.transitions != []}
          hidden={!@selected}
          phx-auto-recover="recover-transition-review"
          for={@reason}
          id="transition-form"
          phx-change="reason"
          phx-submit="transition"
        >
          <div :if={@selected}>
            <h3 id="transition-review-title" tabindex="-1" phx-mounted={JS.focus()}>
              Revisar ação · {@selected["label"]}
            </h3>
            <p :if={@selected["resets_work"]}>
              A confirmação redefine os formulários ou aprovações configurados para esta etapa.
            </p>
            <input type="hidden" name="review_edge" value={@selected_edge} />
            <input type="hidden" name="review_revision" value={@review_revision} />
            <input
              type="hidden"
              name="detail_receipt"
              value={
                DetailReceipt.reference(
                  @current_scope,
                  @data.ticket.id,
                  :staff,
                  :transition,
                  @action_key
                )
              }
            />
            <.input
              :if={@selected["family_instruction"]}
              required
              id="transition-family-instruction"
              field={@reason[:family_instruction]}
              label="Orientação para a família"
              placeholder="Descreva o que a família precisa corrigir."
              type="textarea"
              maxlength="2000"
              phx-debounce="250"
            />
            <.input
              field={@reason[:reason]}
              label={
                if @selected["family_instruction"],
                  do: "Motivo interno",
                  else:
                    if(@selected["require_reason"],
                      do: "Motivo obrigatório",
                      else: "Motivo (opcional)"
                    )
              }
              required={@selected["require_reason"]}
              type="textarea"
              maxlength="2000"
              phx-debounce="250"
            /><div class="transition-buttons">
              <button
                id={"transition-#{@selected["key"]}"}
                name="transition"
                value={@selected["key"]}
                class="btn primary"
                data-authoritative
                disabled={@dirty or @stale}
                data-blocked={to_string(@dirty or @stale)}
                phx-disable-with="Registrando…"
              >Confirmar · {@selected["label"]}</button>
              <button
                id="close-transition-review"
                type="button"
                class="btn"
                phx-click={JS.push("close-transition") |> JS.focus(to: "#case-action-heading")}
                data-confirm={
                  if Enum.any?(@reason.params, fn {_, v} -> v not in [nil, ""] end),
                    do: "Descartar o texto desta ação?"
                }
              >Voltar</button>
            </div>
          </div>
        </.form>
      </section>
      <.link
        id="record-flow-link"
        class="btn"
        navigate={
          InstantflowWeb.RecordNavigation.with_context(
            ~p"/o/#{@current_scope.organization.slug}/processos/#{@data.ticket.workflow_id}/registros/#{@data.ticket.id}/fluxo",
            @record_navigation
          )
        }
      >Ver fluxo desta versão</.link>
      <div :if={@stale} id="stale-warning" class="flash error" role="alert">
        Esta solicitação foi atualizada. Seu rascunho foi preservado.
      </div>
      <p
        id="detail-receipt-status"
        role="status"
        phx-hook="DetailReceipt"
        phx-update="ignore"
        data-receipt-scope={DetailReceipt.scope_key(@current_scope, @data.ticket.id, :staff)}
      >
      </p>
      <div id="request-connection" phx-hook="Collaboration" phx-update="ignore"></div>
      <p :if={@data.archived?} id="archived-record" class="notice" role="status">
        Versão histórica arquivada. Os dados e o histórico foram preservados; esta versão não aceita novas alterações.
      </p>
      <button id="refresh-request" class="btn" phx-click="refresh">Atualizar mantendo rascunhos</button>
      <button :if={@stale} id="review-request" class="btn" phx-click="review">Confirmei a revisão dos dados atuais</button>
      <div class="request-detail-grid">
        <div id="sections" phx-update="stream">
          <section :for={{id, section} <- @streams.sections} id={id} class="card section-card">
            <% definition = Enum.find(@data.section_definitions, &(&1["key"] == section.key)) %>
            <h2 id={"section-heading-#{section.key}"} tabindex="-1">{definition["label"]}</h2><p>
              Revisão do formulário: {section.revision}
            </p>
            <p id={"section-status-#{section.key}"} class="presence-note" role="status">
              <%= cond do %>
                <% @editors[section.key].conflict -> %>
                  Conflito: seu rascunho está preservado nesta aba.
                <% @editors[section.key].dirty -> %>
                  Rascunho não salvo · mantido apenas nesta aba.
                <% section.key in @data.editable -> %>
                  Sem alterações locais · revisão {section.revision} carregada.
                <% true -> %>
                  Somente consulta nesta etapa.
              <% end %>
            </p>
            <button
              :if={@editors[section.key].dirty and not @editors[section.key].conflict}
              class="btn"
              phx-click="discard"
              phx-value-key={section.key}
            >Descartar meu rascunho</button>
            <p
              :if={peers = @editing_peers[section.key]}
              id={"peer-editing-#{section.key}"}
              class="peer-editing presence-note"
            >
              <.icon name="hero-users" />
              {Enum.join(peers, ", ")} {if length(peers) == 1,
                do: "está editando",
                else: "estão editando"} este formulário.
            </p>
            <div
              :if={@editors[section.key].conflict}
              id={"conflict-#{section.key}"}
              class="conflict-panel"
              role="status"
            >
              <strong>Há alterações neste formulário. Seu rascunho foi preservado.</strong>
              <button class="btn" phx-click="compare" phx-value-key={section.key}>Revisar alterações</button>
              <div :if={@editors[section.key].comparing} id={"comparison-#{section.key}"}>
                <h3>Revise o formulário que será salvo</h3>
                <p>
                  Confira cada diferença. Você pode manter o valor salvo ou editar seu rascunho abaixo.
                  Reaplicar prepara o formulário inteiro. Para confirmar, use “Salvar formulário”.
                </p>
                <% proposed = cast_values(definition, @editors[section.key].values) %>
                <div
                  :for={field <- definition["fields"]}
                  id={"comparison-#{section.key}-#{field["key"]}"}
                >
                  <% saved_value = section.values[field["key"]] %>
                  <% draft_value = proposed[field["key"]] %>
                  <h4>{Presentation.read_label(field)}</h4>
                  <dl>
                    <%= if same_field_value?(saved_value, draft_value) do %>
                      <dt>Valor mantido</dt>
                      <dd>{format_field(field, saved_value, @data, section.key)}</dd>
                    <% else %>
                      <dt>Valor salvo</dt>
                      <dd>{format_field(field, saved_value, @data, section.key)}</dd>
                      <dt>Meu rascunho</dt>
                      <dd>{format_field(field, draft_value, @data, section.key)}</dd>
                      <dd>
                        <button
                          id={"keep-saved-#{section.key}-#{field["key"]}"}
                          class="btn"
                          phx-click="keep-saved-field"
                          phx-value-key={section.key}
                          phx-value-field={field["key"]}
                          phx-value-revision={section.revision}
                          phx-value-stage_revision={@data.ticket.stage_revision}
                        >Usar valor salvo de {Presentation.read_label(field)}</button>
                      </dd>
                    <% end %>
                  </dl>
                </div>
                <button
                  :if={section.key in @data.editable}
                  id={"reapply-#{section.key}"}
                  class="btn"
                  phx-click="reapply"
                  phx-value-key={section.key}
                  phx-value-revision={section.revision}
                  phx-value-stage_revision={@data.ticket.stage_revision}
                >Reaplicar formulário revisado</button>
              </div>
              <button class="btn" phx-click="discard" phx-value-key={section.key}>Descartar meu rascunho</button>
            </div>
            <.form
              :for={field <- definition["fields"]}
              :if={
                section.key in @data.editable and field["type"] == "directory_reference" and
                  field["reference"] != nil
              }
              for={@reference_search_forms[section.key <> "." <> field["key"]]}
              id={"directory-search-#{section.key}-#{field["key"]}"}
              phx-change="search-reference"
              phx-value-section={section.key}
              phx-value-field={field["key"]}
            >
              <.input
                field={@reference_search_forms[section.key <> "." <> field["key"]][:query]}
                label={"Buscar #{field["label"]}"}
                maxlength="100"
                phx-debounce="250"
              />
            </.form>
            <.form
              :if={section.key in @data.editable}
              for={@forms[section.key]}
              id={"section-form-#{section.key}"}
              phx-change="draft"
              phx-auto-recover="recover_draft"
              phx-submit="save"
              phx-value-key={section.key}
            >
              <input type="hidden" name="observed[revision]" value={@editors[section.key].revision} />
              <input
                type="hidden"
                name="observed[stage_revision]"
                value={@editors[section.key].stage_revision}
              />
              <input type="hidden" name="observed[key]" value={@editors[section.key].key} />
              <input
                type="hidden"
                name="detail_receipt"
                value={
                  DetailReceipt.reference(
                    @current_scope,
                    @data.ticket.id,
                    :staff,
                    {:save, section.key},
                    @editors[section.key].key
                  )
                }
              />
              <input type="hidden" name="baseline" value={baseline(definition, section.values)} />
              <input type="hidden" name="pending" value={to_string(@editors[section.key].dirty)} />
              <%!-- Establish the dirty draft immediately before debouncing later text edits. --%>
              <.field_input
                :for={field <- definition["fields"]}
                field={@forms[section.key][field["key"]]}
                id={"section-#{section.key}-#{field["key"]}"}
                label={field["label"]}
                type={field["type"]}
                debounce={if @editors[section.key].dirty, do: 250}
                disabled={
                  field["type"] == "attachment" or
                    (field["type"] == "directory_reference" and field["reference"] == nil)
                }
                options={field_options(field, @data, section.key)}
              /><button
                class="btn primary"
                id={"save-#{section.key}"}
                data-authoritative
                phx-disable-with="Salvando…"
              >Salvar formulário</button>
              <span id={"save-progress-#{section.key}"} class="save-progress" role="status">
                Aguardando confirmação do salvamento…
              </span>
            </.form><dl :if={section.key not in @data.editable}>
              <div :for={field <- definition["fields"]}>
                <dt>{Presentation.read_label(field)}</dt><dd>
                  {format_field(field, section.values[field["key"]], @data, section.key)}
                </dd>
              </div>
            </dl>
          </section>
        </div>
        <aside class="request-actions">
          <section :if={@communication_count > 0} id="curated-release" class="card">
            <h2>Comunicações selecionadas · Simulação</h2>
            <.form
              for={@communication_search}
              id="communication-search"
              phx-change="communication-search"
            >
              <.input
                field={@communication_search[:query]}
                label="Buscar destinatário verificado"
                maxlength="100"
                phx-debounce="250"
              />
            </.form>
            <div id="communication-controls" phx-update="stream">
              <article :for={{id, control} <- @streams.communications} id={id}>
                <h3>{control.label}</h3>
                <.form
                  for={@communication_forms[control.key]}
                  id={"release-#{control.key}"}
                  phx-submit="release-communication"
                  phx-value-key={control.key}
                >
                  <.input
                    field={@communication_forms[control.key][:recipient]}
                    id={"release-recipient-#{control.key}"}
                    type="select"
                    label="Destinatário"
                    prompt="Selecione"
                    options={control.recipients}
                  />
                  <button id={"enqueue-#{control.key}"} disabled={@dirty or @stale} class="btn">Liberar conteúdo selecionado</button>
                </.form>
                <p :if={control.message}>
                  Simulação · {Presentation.message_status(control.message.status)}
                </p>
                <button
                  :if={control.message && control.message.retry?}
                  id={"retry-curated-#{control.message.id}"}
                  phx-click="retry-communication"
                  phx-value-id={control.message.id}
                  class="btn"
                >Tentar novamente</button>
                <.form
                  :if={control.message && control.message.resolve?}
                  for={@resolution_form}
                  id={"resolve-#{control.message.id}"}
                  phx-submit="resolve-communication"
                  phx-value-id={control.message.id}
                >
                  <.input
                    field={@resolution_form[:outcome]}
                    id={"resolution-outcome-#{control.message.id}"}
                    type="select"
                    label="Resultado confirmado"
                    options={[{"Sucesso simulado", "succeeded"}, {"Falha simulada", "failed"}]}
                  />
                  <.input
                    field={@resolution_form[:reason]}
                    id={"resolution-reason-#{control.message.id}"}
                    label="Evidência da confirmação"
                    required
                    maxlength="2000"
                  />
                  <button class="btn">Registrar resultado explícito</button>
                </.form>
              </article>
            </div>
          </section>
          <section
            :if={@data.calculations != []}
            id="calculation-status"
            class="card"
            aria-live="polite"
          >
            <h2>Cálculos Python</h2>
            <p>O cálculo preenche apenas a cotação. Revise o resultado antes de avançar.</p>
            <div id="calculation-runs" phx-update="stream">
              <article :for={{id, run} <- @streams.calculations} id={id}>
                <strong>{Instantflow.Calculations.label(run.status)}</strong>
                <p>{run.attempts} tentativa(s)</p>
                <p :if={run.diagnostic}>{run.diagnostic}</p>
                <button
                  :if={run.controllable and run.status in ~w(failed timed_out) and run.attempts < 3}
                  id={"retry-calculation-#{run.id}"}
                  class="btn"
                  phx-click="calculation-control"
                  phx-value-id={run.id}
                  phx-value-operation="retry"
                >Tentar novamente</button>
                <button
                  :if={run.controllable and run.status in ~w(queued running failed timed_out)}
                  id={"cancel-calculation-#{run.id}"}
                  class="btn"
                  phx-click="calculation-control"
                  phx-value-id={run.id}
                  phx-value-operation="cancel"
                >Cancelar cálculo</button>
              </article>
            </div>
          </section>
          <section
            :if={@attachment_options != [] or @document_count > 0 or @documents_before}
            id="private-document-panel"
            class="card"
          >
            <h2>Documentos privados fictícios</h2><p>
              PDF, PNG ou JPEG até 5 MiB. Quarentena e liberação manual; verificação limitada, sem antivírus.
            </p>
            <.form
              :if={@attachment_options != []}
              for={@upload_form}
              id="private-upload-form"
              phx-change="private-upload-change"
              phx-submit="private-upload"
            >
              <.input
                field={@upload_form[:target]}
                type="select"
                label="Campo do documento"
                options={@attachment_options}
              />
              <label for={@uploads.private_document.ref}>Escolher documento fictício</label>
              <.live_file_input upload={@uploads.private_document} />
              <div :for={entry <- @uploads.private_document.entries}>
                <span>{entry.client_name}</span><p :for={
                  _ <- upload_errors(@uploads.private_document, entry)
                }>
                  Arquivo não aceito: confirme o formato e o limite de 5 MiB.
                </p>
              </div>
              <p :for={error <- upload_errors(@uploads.private_document)}>
                Arquivo recusado: {error}
              </p>
              <button
                id="upload-private-document"
                class="btn"
                disabled={@uploads.private_document.entries == []}
              >Enviar para quarentena</button>
            </.form>
            <div id="private-documents" phx-update="stream">
              <article :for={{id, doc} <- @streams.private_documents} id={id}>
                <strong>{doc.filename}</strong><p>{Presentation.document_status(doc.status)}</p>
                <p :if={doc.status == "quarantined"}>{Presentation.quarantine(doc.can_review)}</p>
                <.link
                  :if={doc.status == "ready"}
                  id={"download-private-#{doc.id}"}
                  href={~p"/o/#{@current_scope.organization.slug}/documentos/#{doc.object_key}"}
                >Baixar documento privado</.link>
                <button
                  :if={doc.status == "quarantined" and doc.can_review}
                  id={"release-private-#{doc.id}"}
                  class="btn"
                  phx-click="review-private-document"
                  phx-value-key={doc.object_key}
                  phx-value-accept="true"
                >Revisei: liberar documento fictício</button>
                <button
                  :if={doc.status == "quarantined" and doc.can_review}
                  id={"reject-private-#{doc.id}"}
                  class="btn"
                  phx-click="review-private-document"
                  phx-value-key={doc.object_key}
                  phx-value-accept="false"
                >Recusar documento</button>
                <button
                  :if={doc.section_key in @data.editable and doc.status in ~w(quarantined ready)}
                  id={"delete-private-#{doc.id}"}
                  class="btn"
                  phx-click="delete-private-document"
                  phx-value-key={doc.object_key}
                >Excluir conteúdo</button>
              </article>
            </div>
            <p :if={@document_count == 0} id="private-documents-empty">
              Nenhum documento nesta página.
            </p>
            <nav aria-label="Paginação de documentos">
              <button
                :if={@documents_next_cursor}
                id="older-private-documents"
                class="btn"
                phx-click="older-private-documents"
              >Documentos anteriores</button>
              <button
                :if={@documents_before}
                id="recent-private-documents"
                class="btn"
                phx-click="recent-private-documents"
              >Voltar aos mais recentes</button>
            </nav>
          </section>
          <section :if={@participant_control_count > 0} id="participant-management" class="card">
            <h2>Relacionamentos de participantes</h2>
            <p>
              Adicionar não concede acesso. Verifique o vínculo antes de liberar os dados do registro.
            </p>
            <.form
              for={@participant_search_form}
              id="participant-search-form"
              phx-change="participant-search"
            >
              <.input
                field={@participant_search_form[:query]}
                label="Buscar conta local elegível"
                maxlength="100"
                phx-debounce="250"
              />
            </.form>
            <div id="participant-controls" phx-update="stream">
              <section :for={{id, control} <- @streams.participant_controls} id={id}>
                <h3>{control.label}</h3>
                <.form
                  for={@participant_forms[control.key]}
                  id={"participant-add-#{control.key}"}
                  phx-submit="participant-create"
                  phx-value-relationship={control.key}
                >
                  <.input
                    field={@participant_forms[control.key][:membership_id]}
                    type="select"
                    id={"participant-member-#{control.key}"}
                    label="Conta convidada"
                    prompt="Selecione uma conta"
                    options={control.candidates}
                  />
                  <button id={"participant-create-#{control.key}"} class="btn">Adicionar vínculo pendente</button>
                </.form>
              </section>
            </div>
            <div id="participant-relationships" phx-update="stream">
              <article :for={{id, link} <- @streams.participant_relationships} id={id}>
                <strong>{link.name}</strong><p>{participant_status(link.status)}</p>
                <button
                  :if={link.status != "verified"}
                  id={"participant-verify-#{link.id}"}
                  class="btn"
                  phx-click="participant-state"
                  phx-value-operation="verify"
                  phx-value-relationship={link.key}
                  phx-value-membership={link.membership_id}
                  phx-value-revision={link.revision}
                >Verificar relacionamento</button>
                <button
                  :if={link.status != "revoked"}
                  id={"participant-revoke-#{link.id}"}
                  class="btn"
                  phx-click="participant-state"
                  phx-value-operation="revoke"
                  phx-value-relationship={link.key}
                  phx-value-membership={link.membership_id}
                  phx-value-revision={link.revision}
                >Revogar relacionamento</button>
              </article>
            </div>
          </section>
          <.form
            :if={@data.assignments != []}
            for={@assignment_search}
            id="assignment-search"
            phx-change="assignment-search"
          >
            <.input
              field={@assignment_search[:query]}
              label="Buscar responsável elegível"
              maxlength="100"
              phx-debounce="250"
            />
          </.form>
          <div id="section-assignments" phx-update="stream">
            <section :for={{id, assignment} <- @streams.assignments} id={id} class="card">
              <h2>Atribuir: {assignment.label}</h2>
              <.form
                for={@assignment_form}
                id={"assignment-form-#{assignment.id}"}
                phx-submit="assign-section"
              >
                <input type="hidden" name="assignment[section]" value={assignment.id} />
                <.input
                  name="assignment[membership_id]"
                  id={"assignment-member-#{assignment.id}"}
                  label="Responsável local"
                  type="select"
                  options={assignment.options}
                  prompt="Sem responsável / revogar"
                  value={assignment.membership_id}
                />
                <.input
                  field={@assignment_form[:reason]}
                  id={"assignment-reason-#{assignment.id}"}
                  label="Motivo da atribuição ou revogação"
                  required
                  maxlength="2000"
                />
                <button
                  id={"assign-#{assignment.id}"}
                  class="btn"
                  disabled={@dirty or @stale or not (assignment.editable? or assignment.revocable?)}
                >Salvar atribuição</button>
              </.form>
            </section>
          </div>
          <section class="card">
            <span class="badge sim">◇ Integrações simuladas</span><h2>Entregas</h2><div
              id="deliveries"
              phx-update="stream"
            >
              <div :for={{id, delivery} <- @streams.deliveries} id={id} class="delivery-row">
                <strong>{delivery_kind(delivery.kind)}</strong><p>
                  {Presentation.message_status(delivery.status)} · {delivery.attempts} tentativa(s)
                </p><button
                  :if={delivery.status == "failed" and @data.can_retry}
                  id={"retry-#{delivery.id}"}
                  class="btn"
                  data-authoritative
                  phx-click="retry"
                  phx-value-id={delivery.id}
                >Tentar novamente</button>
              </div>
            </div>
            <div class="actions">
              <button
                :if={@deliveries_next_cursor}
                id="older-deliveries"
                class="btn"
                phx-click="older-deliveries"
              >Entregas anteriores</button>
              <button
                :if={@deliveries_before}
                id="recent-deliveries"
                class="btn"
                phx-click="recent-deliveries"
              >Entregas recentes</button>
            </div>
          </section>
        </aside>
      </div>
      <section class="card history-card">
        <h2>Histórico</h2><div id="history" phx-update="stream">
          <article :for={{id, event} <- @streams.events} id={id}>
            <strong>{event_label(event, @data)}</strong><small>{event.actor_name ||
              "Pessoa ##{event.actor_id}"} · {Map.fetch!(
              @history_times,
              event.inserted_at
            )}</small><p :if={event.reason}>{event.reason}</p>
          </article>
        </div>
        <div class="actions">
          <button :if={@history_next_cursor} id="older-history" class="btn" phx-click="older-history">Eventos anteriores</button>
          <button :if={@history_before} id="recent-history" class="btn" phx-click="recent-history">Eventos recentes</button>
        </div>
      </section>
    </Layouts.app>
    """
  end

  defp event_label(%{operation: "save:" <> key}, data),
    do: section_event_label("Formulário salvo", key, data)

  defp event_label(%{operation: "assign:" <> key}, data),
    do: section_event_label("Atribuição de responsável atualizada", key, data)

  defp event_label(%{operation: "document:" <> operation}, data) do
    [action, reference] = String.split(operation, ":", parts: 2)
    [section | _] = String.split(reference, ".", parts: 2)

    label =
      Map.get(
        %{
          "upload" => "Documento enviado",
          "ready" => "Documento liberado",
          "rejected" => "Documento rejeitado",
          "delete" => "Documento excluído"
        },
        action,
        "Documento atualizado"
      )

    section_event_label(label, section, data)
  end

  defp event_label(%{operation: "create"}, _), do: "Solicitação criada"

  defp event_label(event, data) do
    case Enum.find(data.version.definition["transitions"], &(&1["key"] == event.operation)) do
      nil -> event.operation
      edge -> edge["label"]
    end
  end

  defp section_event_label(action, key, data) do
    case Enum.find(data.section_definitions, &(&1["key"] == key)) do
      nil -> action
      section -> action <> " · " <> section["label"]
    end
  end
end
