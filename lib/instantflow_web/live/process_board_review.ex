defmodule InstantflowWeb.ProcessBoardReview do
  @moduledoc false
  import Phoenix.Component, only: [assign: 3, to_form: 2]
  import Phoenix.LiveView, only: [push_event: 3, put_flash: 3]
  alias Instantflow.WorkflowRuntime.BoardActions
  alias InstantflowWeb.{ProcessRoutes, RuntimeErrors}

  def handle("board-targets", %{"id" => id}, socket, _reload) do
    destinations =
      case open_card(socket, id) do
        {:ok, card} -> card.actions |> Enum.map(& &1.stage) |> Enum.uniq()
        _ -> []
      end

    {:reply, %{destinations: destinations}, socket}
  end

  def handle("board-review", %{"id" => id} = params, socket, _reload) do
    case open_card(socket, id) do
      {:ok, card} ->
        {:noreply, show(socket, card, params["destination"])}

      _ ->
        {:noreply,
         dismiss(socket)
         |> put_flash(:error, "Esta ação deixou de estar disponível.")
         |> focus(id(id))}
    end
  end

  def handle("board-review-change", %{"board_review" => params}, socket, _) when is_map(params) do
    with %{token: token, stale?: false, actions: actions} = review <- socket.assigns.board_review,
         ^token <- params["token"] do
      edge = Enum.find(actions, &(&1.id == params["edge"]))
      reason = if edge && edge.require_reason, do: text(params["reason"]), else: ""
      instruction = if edge && edge.family_instruction?, do: text(params["family_instruction"])

      {:noreply,
       assign(socket, :board_review, %{
         review
         | form: form(token, edge && edge.id, reason, instruction),
           notice: nil
       })}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle("board-confirm", %{"board_review" => params}, socket, reload) when is_map(params) do
    token = params["token"]

    socket =
      with %{token: ^token, stale?: false} = review <- socket.assigns.board_review,
           true <- same_board?(socket, review),
           %{} = edge <- Enum.find(review.actions, &(&1.id == params["edge"])),
           {:ok, _} <-
             BoardActions.confirm(
               socket.assigns.current_scope,
               review,
               edge.id,
               params["reason"] || "",
               token,
               if(edge.family_instruction?, do: params["family_instruction"])
             ) do
        socket
        |> dismiss()
        |> reload.()
        |> put_flash(:info, "Ação confirmada.")
        |> focus(review.id)
      else
        {:error, :conflict} ->
          socket |> mark_stale() |> reload.()

        {:error, error} when error in [:forbidden, :not_found, :retired_version] ->
          socket
          |> dismiss()
          |> reload.()
          |> put_flash(:error, RuntimeErrors.message(error))
          |> focus(socket.assigns.board_review.id)

        {:error, error} ->
          review = socket.assigns.board_review

          assign(socket, :board_review, %{
            review
            | notice:
                RuntimeErrors.transition(
                  socket.assigns.current_scope,
                  review.id,
                  params["edge"],
                  error,
                  {:board, review.workflow_id, review.pin, review.source}
                ),
              form:
                form(
                  review.token,
                  params["edge"],
                  text(params["reason"]),
                  text(params["family_instruction"])
                )
          })

        _ ->
          socket
      end

    {:noreply, push_event(socket, "board-command-settled", %{token: token})}
  end

  def handle("board-refresh-review", _, socket, _) do
    case socket.assigns.board_review do
      nil ->
        {:noreply, socket}

      review ->
        with true <- same_board?(socket, review),
             {:ok, fresh} <- read_card(socket, review.id) do
          {:noreply, show(socket, fresh, review.destination)}
        else
          _ -> {:noreply, dismiss(socket) |> focus(review.id)}
        end
    end
  end

  def handle("board-receipt", %{"id" => id, "token" => token}, socket, reload) do
    board = socket.assigns.stage_board

    confirmed =
      with ticket when is_integer(ticket) <- id(id),
           {:ok, _} <- Ecto.UUID.cast(token),
           true <-
             board.version != nil && board.source != nil,
           :confirmed <-
             BoardActions.receipt(
               socket.assigns.current_scope,
               socket.assigns.workflow_id,
               board.version.id,
               board.source.key,
               ticket,
               token
             ),
           do: true,
           else: (_ -> false)

    socket = if confirmed, do: socket |> dismiss() |> reload.(), else: socket
    {:reply, %{confirmed: confirmed}, socket}
  end

  def handle("board-cancel", _, socket, _) do
    case socket.assigns.board_review do
      nil -> {:noreply, socket}
      review -> {:noreply, socket |> dismiss() |> focus(review.id)}
    end
  end

  def handle(_, _, socket, _), do: {:noreply, socket}

  def reconcile(%{assigns: %{board_review: nil}} = socket), do: socket

  def reconcile(socket) do
    old = socket.assigns.board_review

    with true <- same_board?(socket, old),
         {:ok, fresh} <- read_card(socket, old.id),
         true <- fresh.stage != old.stage || fresh.actions != [] || fresh.handoff != nil do
      fresh = scope_actions(fresh, old.destination)

      stale =
        old.stale? ||
          Map.take(old, ~w(revision stage_revision section_revisions actions fields handoff)a) !=
            Map.take(fresh, ~w(revision stage_revision section_revisions actions fields handoff)a)

      review = Map.merge(old, fresh)
      review = %{review | stale?: stale, notice: if(stale, do: stale_notice(), else: old.notice)}
      assign(socket, :board_review, review)
    else
      _ -> socket |> dismiss() |> focus(old.id)
    end
  end

  defp open_card(socket, raw_id) do
    id = id(raw_id)

    if MapSet.member?(socket.assigns.board_action_ids, id),
      do: read_card(socket, id),
      else: {:error, :forbidden}
  end

  defp read_card(socket, id) do
    board = socket.assigns.stage_board

    BoardActions.review(
      socket.assigns.current_scope,
      socket.assigns.workflow_id,
      board.version.id,
      board.source.key,
      id
    )
  end

  defp same_board?(socket, review) do
    board = socket.assigns.stage_board

    board.version != nil && board.source != nil &&
      socket.assigns.workflow_id == review.workflow_id && board.version.id == review.pin &&
      board.source.key == review.source
  end

  defp show(socket, fresh, destination) do
    review = scope_actions(fresh, destination)

    if review.actions == [] && is_nil(review.handoff) do
      dismiss(socket)
      |> put_flash(:info, "Nenhuma ação disponível nesta etapa.")
      |> focus(review.id)
    else
      token = Ecto.UUID.generate()

      selected =
        case review.actions do
          [only] -> only.id
          _ -> nil
        end

      assign(
        socket,
        :board_review,
        Map.merge(review, %{
          token: token,
          form: form(token, selected, "", nil),
          stale?: false,
          notice: nil,
          destination: destination
        })
      )
    end
  end

  defp scope_actions(review, nil), do: review

  defp scope_actions(review, destination) do
    %{review | actions: Enum.filter(review.actions, &(&1.stage == destination)), handoff: nil}
  end

  def handoff(nil, _scope, _workflow), do: nil

  def handoff(handoff, scope, workflow),
    do: %{
      label: "Abrir fechamento do atendimento",
      path: ProcessRoutes.page_path(scope, workflow, handoff.page, handoff.id)
    }

  defp id(n) when is_integer(n) and n > 0 and n <= 9_223_372_036_854_775_807, do: n

  defp id(value) when is_binary(value) and byte_size(value) <= 19 do
    case Integer.parse(value) do
      {number, ""} -> id(number)
      _ -> nil
    end
  end

  defp id(_), do: nil

  defp text(v) when is_binary(v), do: String.slice(v, 0, 2000)
  defp text(_), do: ""

  defp form(token, edge, reason, instruction),
    do:
      to_form(
        %{
          "token" => token,
          "edge" => edge || "",
          "reason" => reason,
          "family_instruction" => instruction
        },
        as: :board_review
      )

  defp dismiss(socket), do: assign(socket, :board_review, nil)
  defp focus(socket, id), do: push_event(socket, "board-focus-ticket", %{id: id})
  defp stale_notice, do: "O registro mudou. Revise os dados atuais antes de confirmar."

  defp mark_stale(socket),
    do:
      assign(socket, :board_review, %{
        socket.assigns.board_review
        | stale?: true,
          notice: stale_notice()
      })
end
