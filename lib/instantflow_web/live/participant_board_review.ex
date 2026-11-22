defmodule InstantflowWeb.ParticipantBoardReview do
  @moduledoc false
  import Phoenix.Component, only: [assign: 2, assign: 3, to_form: 2]
  import Phoenix.LiveView, only: [put_flash: 3, push_event: 3]
  alias Instantflow.WorkflowRuntime.ParticipantPages

  def handle("board-targets", %{"id" => raw_id}, socket, _reload) do
    destinations =
      case read_card(socket, id(raw_id)) do
        {:ok, review} ->
          review.actions
          |> Enum.map(& &1.to)
          |> Enum.filter(&(&1 in socket.assigns.board.visible_stages))
          |> Enum.uniq()

        _ ->
          []
      end

    {:reply, %{destinations: destinations}, socket}
  end

  def handle("board-review", %{"id" => raw_id} = params, socket, _reload) do
    with {:ok, review} <- read_card(socket, id(raw_id)),
         true <-
           is_nil(params["destination"]) or
             params["destination"] in socket.assigns.board.visible_stages,
         projection = restrict_destination(review, params["destination"]),
         [_ | _] <- projection.actions do
      {:noreply, open_review(socket, projection, params["destination"])}
    else
      _ ->
        {:noreply,
         socket
         |> reset()
         |> put_flash(:error, "Esta ação não está mais disponível.")
         |> push_event("board-focus-ticket", %{id: id(raw_id)})}
    end
  end

  def handle(
        "board-review-change",
        %{"board_review" => form},
        %{assigns: %{review: review}} = socket,
        _reload
      )
      when is_map(form) and not is_nil(review) do
    if form["token"] == socket.assigns.review_form[:token].value do
      {:noreply,
       assign(
         socket,
         :review_form,
         to_form(Map.take(form, ~w(token edge reason family_instruction)), as: :board_review)
       )}
    else
      {:noreply, socket}
    end
  end

  def handle("board-refresh-review", _, %{assigns: %{review: %{id: id}}} = socket, _reload) do
    case current_review(socket, id) do
      {:ok, %{actions: []}} ->
        {:noreply,
         socket
         |> reset()
         |> put_flash(:info, "O registro não tem mais ações disponíveis nesta etapa.")
         |> push_event("board-focus-ticket", %{id: id})}

      {:ok, review} ->
        {:noreply, open_review(socket, review, socket.assigns.review_destination)}

      _ ->
        {:noreply, unavailable_review(socket)}
    end
  end

  def handle("board-cancel", _, socket, _reload) do
    id = socket.assigns.review && socket.assigns.review.id
    {:noreply, socket |> reset() |> push_event("board-focus-ticket", %{id: id})}
  end

  def handle("board-confirm", %{"board_review" => form}, socket, reload) when is_map(form) do
    a = socket.assigns
    token = form["token"]

    socket =
      cond do
        !a.review || !a.board || !a.board.version ->
          unavailable_review(socket)

        a.review_stale? || token != a.review_form[:token].value ->
          assign(socket, :review_notice, "Confira a revisão atual antes de confirmar.")

        true ->
          result =
            ParticipantPages.confirm_review(
              a.current_scope,
              a.workflow_id,
              a.page_key,
              a.review,
              form["edge"],
              form["reason"],
              token,
              form["family_instruction"]
            )

          case result do
            {:ok, _} ->
              message =
                if a.review.family_correction &&
                     form["edge"] == a.review.family_correction.resubmit,
                   do:
                     InstantflowWeb.FamilyCorrectionComponents.sent_message(
                       a.review.family_correction
                     ),
                   else: "Ação confirmada para o registro ##{a.review.id}."

              socket
              |> reset()
              |> reload.()
              |> put_flash(:info, message)
              |> push_event("board-focus-ticket", %{id: a.review.id})

            {:error, reason} ->
              socket |> reload.() |> review_error(reason, form["edge"])
          end
      end

    {:noreply, push_event(socket, "board-command-settled", %{token: token})}
  end

  def handle("board-receipt", %{"id" => raw_id, "token" => token}, socket, reload) do
    a = socket.assigns
    id = id(raw_id)

    confirmed =
      a.board && a.board.version && id && is_binary(token) && byte_size(token) in 1..128 &&
        ParticipantPages.board_receipt(
          a.current_scope,
          a.workflow_id,
          a.page_key,
          a.board.version.id,
          id,
          token
        ) == :confirmed

    {:reply, %{confirmed: confirmed == true},
     if(confirmed, do: socket |> reset() |> reload.(), else: socket)}
  end

  def handle(_event, _params, socket, _reload), do: {:noreply, socket}

  defp read_card(%{assigns: %{board: %{version: %{id: pin}, actions: hints}}} = socket, id) do
    if Map.has_key?(hints, id),
      do:
        ParticipantPages.review(
          socket.assigns.current_scope,
          socket.assigns.workflow_id,
          socket.assigns.page_key,
          pin,
          id
        ),
      else: {:error, :not_found}
  end

  defp read_card(_, _), do: {:error, :not_found}

  defp current_review(socket, id) do
    a = socket.assigns

    with %{version: %{id: pin}} <- a.board,
         true <- pin == a.review.version_id,
         {:ok, review} <-
           ParticipantPages.review(a.current_scope, a.workflow_id, a.page_key, pin, id) do
      {:ok, restrict_destination(review, a.review_destination)}
    else
      _ -> {:error, :not_found}
    end
  end

  defp restrict_destination(review, nil), do: review

  defp restrict_destination(review, destination),
    do: %{review | actions: Enum.filter(review.actions, &(&1.to == destination))}

  defp open_review(socket, review, destination) do
    edge =
      case review.actions do
        [only] -> only.id
        _ -> ""
      end

    assign(socket,
      review: review,
      review_destination: destination,
      review_notice: nil,
      review_stale?: false,
      review_form:
        to_form(%{"token" => Ecto.UUID.generate(), "edge" => edge, "reason" => ""},
          as: :board_review
        )
    )
  end

  def reset(socket),
    do:
      assign(socket,
        review: nil,
        review_notice: nil,
        review_stale?: false,
        review_destination: nil,
        review_form: to_form(%{}, as: :board_review)
      )

  defp unavailable_review(socket) do
    id = socket.assigns.review && socket.assigns.review.id

    socket
    |> reset()
    |> put_flash(:error, "Esta revisão não está mais disponível.")
    |> push_event("board-focus-ticket", %{id: id})
  end

  def reconcile(%{assigns: %{review: nil}} = socket), do: socket

  def reconcile(socket) do
    case current_review(socket, socket.assigns.review.id) do
      {:ok, fresh} when fresh == socket.assigns.review ->
        socket

      {:ok, fresh} ->
        assign(socket,
          review: fresh,
          review_stale?: true,
          review_notice: "O registro mudou. Confira os dados atuais e revise a ação novamente."
        )

      _ ->
        unavailable_review(socket)
    end
  end

  defp review_error(%{assigns: %{review: nil}} = socket, _reason, _edge), do: socket
  defp review_error(%{assigns: %{review_stale?: true}} = socket, _reason, _edge), do: socket

  defp review_error(socket, :conflict, _edge),
    do:
      assign(socket,
        review_stale?: true,
        review_notice: "O registro mudou. Confira os dados atuais antes de continuar."
      )

  defp review_error(socket, reason, edge) do
    a = socket.assigns

    notice =
      InstantflowWeb.RuntimeErrors.transition(
        a.current_scope,
        a.review.id,
        edge,
        reason,
        {:participant, a.workflow_id, a.page_key}
      )

    assign(socket, :review_notice, notice)
  end

  defp id(raw) do
    case Ecto.Type.cast(:id, raw) do
      {:ok, n} when is_integer(n) and n > 0 and n <= 9_223_372_036_854_775_807 -> n
      _ -> nil
    end
  end
end
