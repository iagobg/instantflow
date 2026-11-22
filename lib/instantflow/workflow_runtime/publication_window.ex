defmodule Instantflow.WorkflowRuntime.PublicationWindow do
  @moduledoc false

  # Count authorized options, retaining only one bounded page. An explicit pin
  # selects its containing page; otherwise an oversized page clamps to the last.
  def select(options, requested_page, pin, limit) do
    prefer = if is_function(pin, 1), do: pin, else: &(&1.id == pin)

    {items, page, total, _found_pin} =
      options
      |> Stream.chunk_every(limit)
      |> Stream.with_index(1)
      |> Enum.reduce({[], 1, 0, false}, fn {items, number}, {kept, page, total, found_pin} ->
        match = Enum.any?(items, prefer)

        if !found_pin && (match || number <= requested_page) do
          {items, number, total + length(items), match}
        else
          {kept, page, total + length(items), found_pin}
        end
      end)

    %{options: items, page: page, total: total}
  end
end
