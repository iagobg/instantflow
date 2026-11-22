defmodule InstantflowWeb.OrderDraft do
  @moduledoc "Keep an encrypted, time-limited copy of the operator's unsent batch in the current tab."
  import Phoenix.Component, only: [assign: 2, to_form: 2]
  import Phoenix.LiveView, only: [push_event: 3, put_flash: 3, stream: 4]
  alias Instantflow.Operations
  alias InstantflowWeb.Endpoint

  @salt "unsent-order-v1"
  @lifetime 4 * 60 * 60

  def scope_key(scope, visit) do
    Enum.join([scope.organization_id, scope.id, visit.version.id, visit.session.id], "/")
  end

  def editable?(a),
    do: a.visit != nil && a.can_operate && a.visit.session.status == "open" && !a.visit.archived?

  def reset(socket) do
    socket
    |> assign(
      cart: %{},
      order_review: nil,
      batch_key: Ecto.UUID.generate(),
      batch_form: to_form(%{}, as: :batch)
    )
    |> stream(:cart_items, [], reset: true)
  end

  def changed(socket) do
    socket |> assign(batch_key: Ecto.UUID.generate(), order_review: nil) |> remember()
  end

  def remember(socket) do
    a = socket.assigns
    scope = scope_key(a.current_scope, a.visit)

    token =
      if map_size(a.cart) > 0 do
        payload =
          {scope, a.visit.session.resource_id, a.batch_key,
           a.batch_form[:responsible_actor].value, a.cart}

        Phoenix.Token.encrypt(Endpoint, @salt, payload, max_age: @lifetime)
      end

    push_event(socket, "order-draft-store", %{
      scope: scope,
      token: token,
      expires_at: System.system_time(:second) + @lifetime
    })
  end

  def inspect_saved(socket, token, apply? \\ false) do
    a = socket.assigns
    scope = scope_key(a.current_scope, a.visit)

    with true <- is_binary(token) and byte_size(token) <= 512_000,
         {:ok, {^scope, resource, key, responsible, cart}} <-
           Phoenix.Token.decrypt(Endpoint, @salt, token, max_age: @lifetime),
         {:ok, preview} <-
           Operations.review_unsent_batch(
             a.current_scope,
             a.workflow_id,
             a.visit_id,
             a.visit.version.id,
             resource,
             key,
             cart
           ) do
      if apply? && a.order_review && a.order_review.preview == preview &&
           a.order_review.token == token do
        socket
        |> assign(
          cart: preview.cart,
          order_review: nil,
          batch_key: key,
          batch_form: to_form(%{"responsible_actor" => responsible}, as: :batch)
        )
        |> stream(:cart_items, Map.values(preview.cart), reset: true)
        |> remember()
        |> put_flash(:info, "Rascunho restaurado. Confira o lote antes de registrar.")
      else
        assign(socket, order_review: %{preview: preview, token: token, responsible: responsible})
      end
    else
      :registered ->
        clear(socket)
        |> put_flash(:info, "Este lote já foi registrado. Confira os tickets do atendimento.")

      _ ->
        clear(socket)
        |> put_flash(:info, "O rascunho deste atendimento expirou ou está indisponível.")
    end
  end

  def clear(socket), do: socket |> reset() |> remember()
end
