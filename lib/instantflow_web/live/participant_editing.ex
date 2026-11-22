defmodule InstantflowWeb.ParticipantEditing do
  @moduledoc false
  import Phoenix.Component, only: [assign: 2, assign: 3]
  import Phoenix.LiveView, only: [connected?: 1, stream: 3]
  alias Instantflow.Collaboration.Presence
  alias Instantflow.WorkflowRuntime.ParticipantPages

  def init(socket),
    do:
      assign(socket,
        active_ref: nil,
        activity_timer: nil,
        peer_fields: MapSet.new(),
        presence_topic: nil,
        presence_refresh: nil
      )

  def subscribe(socket, key) do
    a = socket.assigns
    topic = Presence.participant_topic(a.current_scope.organization_id, a.record_id, key)

    if connected?(socket) && a.presence_topic != topic do
      socket = leave(socket)
      Phoenix.PubSub.subscribe(Instantflow.PubSub, topic)
      assign(socket, :presence_topic, topic)
    else
      socket
    end
  end

  def leave(socket) do
    socket = stop(socket, socket.assigns.active_ref)

    if topic = socket.assigns.presence_topic,
      do: Phoenix.PubSub.unsubscribe(Instantflow.PubSub, topic)

    if ref = socket.assigns.presence_refresh, do: Process.cancel_timer(ref)
    assign(socket, presence_topic: nil, presence_refresh: nil, peer_fields: MapSet.new())
  end

  def start(socket, ref) do
    if old = socket.assigns.activity_timer, do: Process.cancel_timer(old)
    timer = :erlang.start_timer(Presence.idle_timeout_ms(), self(), :participant_editing_idle)
    assign(socket, active_ref: ref, activity_timer: timer)
  end

  def stop(%{assigns: %{active_ref: ref}} = socket, ref) when is_binary(ref) do
    Presence.untrack(
      self(),
      socket.assigns.presence_topic,
      to_string(socket.assigns.current_scope.id)
    )

    Process.cancel_timer(socket.assigns.activity_timer)
    assign(socket, active_ref: nil, activity_timer: nil)
  end

  def stop(socket, _), do: socket

  def schedule(socket, topic) do
    if topic == socket.assigns.presence_topic && is_nil(socket.assigns.presence_refresh) do
      timer = :erlang.start_timer(30, self(), :participant_peers)
      assign(socket, :presence_refresh, timer)
    else
      socket
    end
  end

  def refresh(socket, active_ref, reload) do
    a = socket.assigns
    fields = a.data.fields

    with {:ok, p} <-
           ParticipantPages.presence(
             a.current_scope,
             a.workflow_id,
             a.page_key,
             a.record_id,
             active_ref
           ),
         true <-
           p.revision == a.data.revision && p.authorization == a.data.authorization &&
             p.readable == MapSet.new(fields, & &1.ref) &&
             p.editable == MapSet.new(Enum.filter(fields, & &1.editable?), & &1.ref) do
      changed =
        Enum.filter(
          fields,
          &(MapSet.member?(a.peer_fields, &1.ref) != MapSet.member?(p.peer_fields, &1.ref))
        )

      socket |> assign(:peer_fields, p.peer_fields) |> stream(:fields, changed)
    else
      _ -> reload.(socket)
    end
  end
end
