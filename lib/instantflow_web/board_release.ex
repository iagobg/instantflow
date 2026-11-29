defmodule InstantflowWeb.BoardRelease do
  @moduledoc false

  def handle(module, event, params, socket, reload) do
    cond do
      Instantflow.BoardRollout.allowed_event?(event, params) ->
        module.handle(event, params, socket, reload)

      event == "board-targets" ->
        {:reply, %{destinations: []}, socket}

      true ->
        module.handle("board-cancel", %{}, socket, reload)
    end
  end

  # A board-only declaration can already supply its rows to the existing list UI.
  def lists(views) do
    Enum.map(views, fn
      %{type: "board"} = view ->
        Map.merge(view, %{
          source_key: view.key,
          key: "list-" <> view.key,
          type: "table",
          view_label: "Lista · " <> view.view_label
        })

      view ->
        view
    end)
  end

  def select_list([], _requested), do: nil

  def select_list(views, requested) do
    Enum.find(views, &(&1.key == requested || Map.get(&1, :source_key) == (requested || ""))) ||
      Enum.find(views, &(&1.type == "table")) || hd(views)
  end
end
