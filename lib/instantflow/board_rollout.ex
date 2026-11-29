defmodule Instantflow.BoardRollout do
  @moduledoc "Release controls for the three optional board interactions. Detail stays available."
  def reading?, do: Application.get_env(:instantflow, :process_boards, true)
  def actions?, do: reading?() and Application.get_env(:instantflow, :board_actions, true)
  def drag?, do: actions?() and Application.get_env(:instantflow, :board_drag, true)

  def allowed_event?("board-receipt", _params), do: true
  def allowed_event?("board-cancel", _params), do: true
  def allowed_event?("board-targets", _params), do: drag?()
  def allowed_event?("board-review", %{"destination" => _}), do: drag?()
  def allowed_event?(_event, _params), do: actions?()
end
