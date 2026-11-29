defmodule InstantflowWeb.CaseCreation do
  @moduledoc "Tab-scoped recovery for staff case creation before a ticket ID is known."
  use InstantflowWeb, :html
  alias Instantflow.WorkflowRuntime
  alias Phoenix.LiveView

  def new_form, do: to_form(%{"creation_key" => Ecto.UUID.generate()}, as: :request)

  defp storage_scope(actor, {:publication, _, pin}),
    do: "#{actor.organization_id}/#{actor.id}/version/#{pin}"

  defp storage_scope(actor, _source), do: "#{actor.organization_id}/#{actor.id}/current"

  defp workflow(:queue), do: nil
  defp workflow({:process, id}), do: id
  defp workflow({:publication, id, _pin}), do: id

  attr :actor, :map, required: true
  attr :source, :any, required: true
  attr :event, :string, required: true

  def recovery(assigns) do
    ~H"""
    <div
      id={"creation-recovery-#{String.replace(storage_scope(@actor, @source), "/", "-")}-#{workflow(@source)}"}
      phx-hook="CaseCreation"
      phx-update="ignore"
      data-scope={storage_scope(@actor, @source)}
      data-event={@event}
      data-workflow={workflow(@source)}
      hidden
    >
      <p role="status" data-message></p>
      <button class="btn" type="button" data-retry>Tentar a abertura novamente</button>
      <button class="btn" type="button" data-dismiss>Descartar tentativa</button>
    </div>
    """
  end

  # A redirect can be lost independently of an earlier pushed event. Only the
  # destination acknowledges a navigation, after the new case actually opens.
  def confirmation(assigns) do
    ~H"""
    <span
      :if={receipt = Phoenix.Flash.get(@flash, :case_creation)}
      id="creation-confirmed"
      phx-mounted={JS.dispatch("instantflow:case-opened", detail: receipt)}
      hidden
    ></span>
    """
  end

  def handle(event, params, socket, source, path) do
    scope = socket.assigns.current_scope

    with {:ok, key} <- Ecto.UUID.cast(params["creation_key"]),
         {:ok, command} <- command(source, params, key) do
      ack = %{
        scope: storage_scope(scope, source),
        workflow: to_string(command["workflow_id"]),
        key: key
      }

      execute(event, socket, scope, command, ack, path)
    else
      _ when event == "recover-creation" -> {:reply, %{status: "unknown"}, socket}
      _ -> {:error, :invalid_command, socket}
    end
  end

  defp execute("recover-creation", socket, scope, command, ack, path) do
    case WorkflowRuntime.creation_receipt(scope, command) do
      :unknown -> {:reply, %{status: "unknown"}, socket}
      result -> complete(socket, result, ack, path)
    end
  end

  defp execute(:unavailable, socket, _, _, ack, _), do: {:error, :forbidden, settle(socket, ack)}

  defp execute(_, socket, scope, command, ack, path) do
    case WorkflowRuntime.command(scope, command) do
      {:ok, _} ->
        complete(socket, WorkflowRuntime.creation_receipt(scope, command), ack, path)

      {:error, :forbidden} ->
        # A creator can hand off a case without being able to open its detail.
        case WorkflowRuntime.creation_receipt(scope, command) do
          :handed_off -> complete(socket, :handed_off, ack, path)
          _ -> {:error, :forbidden, settle(socket, ack)}
        end

      {:error, reason} ->
        {:error, reason, settle(socket, ack)}
    end
  end

  defp command(:queue, %{"request" => %{"workflow_id" => value}}, key) do
    with {:ok, id} <- Ecto.Type.cast(:id, value),
         true <- is_integer(id) and id > 0 and id < 9_223_372_036_854_775_807 do
      command({:process, id}, %{}, key)
    else
      _ -> :error
    end
  end

  defp command({:process, id}, _, key) when is_integer(id),
    do: {:ok, %{"operation" => "create", "workflow_id" => id, "key" => key}}

  defp command({:publication, id, pin}, _, key) when is_integer(id) and is_integer(pin),
    do:
      {:ok,
       %{"operation" => "create", "workflow_id" => id, "expected_version_id" => pin, "key" => key}}

  defp command(_, _, _), do: :error

  defp complete(socket, {:ok, id}, ack, path) do
    {:noreply,
     socket |> LiveView.put_flash(:case_creation, ack) |> LiveView.push_navigate(to: path.(id))}
  end

  defp complete(socket, _handoff, ack, _path) do
    {:noreply,
     socket
     |> settle(ack)
     |> LiveView.put_flash(:info, "Registro iniciado e encaminhado à equipe responsável.")}
  end

  defp settle(socket, ack) do
    socket
    |> assign(:creation_form, new_form())
    |> LiveView.push_event("case-creation-settled", ack)
  end
end
