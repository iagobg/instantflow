defmodule Instantflow.WorkflowRuntime.FilterValue do
  @moduledoc "Keep configured filter links short while preserving the text selected in the form."

  # A view may select ten fields. Count the encoded URL bytes so even a full
  # selection of Unicode values fits in an ordinary request line.
  def for_navigation(value) when is_binary(value) do
    if byte_size(value) <= 256 and byte_size(URI.encode_www_form(value)) <= 256,
      do: value,
      else: %{"sha256" => digest(value)}
  end

  def for_navigation(value) when is_integer(value), do: for_navigation(Integer.to_string(value))

  def for_navigation(%{"sha256" => hash}) when is_binary(hash) and byte_size(hash) == 64,
    do: %{"sha256" => hash}

  def for_navigation(_), do: nil

  def selected(%{"sha256" => hash}, options),
    do: Enum.find(options, &(is_binary(&1) and digest(&1) == hash))

  def selected(value, _options), do: value

  defp digest(text), do: :crypto.hash(:sha256, text) |> Base.encode16(case: :lower)
end
