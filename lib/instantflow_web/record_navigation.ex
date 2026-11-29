defmodule InstantflowWeb.RecordNavigation do
  @moduledoc "Bounded navigation hints. Runtime owners reauthorize every restored query."
  use InstantflowWeb, :verified_routes
  alias Instantflow.WorkflowRuntime.FilterValue

  def context(value) when is_map(value) do
    scalar(value, ~w(source view page_key view_page ticket_search search_page focus_ticket))
    |> Map.put("filters", filters(value["filters"]))
    |> Enum.reject(fn {_, v} -> v in ["", %{}] end)
    |> Map.new()
  end

  def context(_), do: %{}

  def filters(value) when is_map(value) do
    scalar(value, ~w(query stage assigned_to version_id page columns_page version_page))
    |> put_nested("fields", value["fields"], 10, 129, &FilterValue.for_navigation/1)
    |> put_nested("column_pages", value["column_pages"], 10, 100, &scalar_text/1)
  end

  def filters(_), do: %{}

  def with_context(path, context) when context == %{}, do: path

  def with_context(path, context),
    do: path <> "?" <> Plug.Conn.Query.encode(%{"context" => context(context)})

  def queue_params(params) do
    scalar(params, ~w(query stage page view view_page focus_ticket))
    |> Enum.reject(fn {key, value} ->
      value == "" or (key in ~w(page view_page) and value == "1")
    end)
    |> Map.new()
  end

  def queue_path(scope, params) do
    ~p"/o/#{scope.organization.slug}/solicitacoes?#{queue_params(params)}"
  end

  def return_path(scope, _workflow_id, %{"source" => "queue"} = context) do
    params =
      Map.merge(context["filters"] || %{}, Map.take(context, ~w(view view_page focus_ticket)))

    queue_path(scope, params)
  end

  def return_path(scope, workflow_id, context), do: process_path(scope, workflow_id, context)

  def process_path(scope, workflow_id, context) do
    path =
      case context["page_key"] do
        nil -> ~p"/o/#{scope.organization.slug}/processos/#{workflow_id}"
        page -> ~p"/o/#{scope.organization.slug}/processos/#{workflow_id}/p/#{page}"
      end

    with_context(path, context)
  end

  defp scalar(value, keys) do
    for key <- keys,
        item = value[key],
        text = scalar_text(item),
        into: %{},
        do: {key, text}
  end

  defp scalar_text(item) when is_integer(item), do: scalar_text(Integer.to_string(item))
  defp scalar_text(item) when is_binary(item) and byte_size(item) <= 500, do: item
  defp scalar_text(_), do: nil

  defp put_nested(result, key, value, limit, key_bytes, normalize) when is_map(value) do
    values =
      value
      |> Enum.filter(fn {k, _} -> is_binary(k) and byte_size(k) <= key_bytes end)
      |> Enum.sort()
      |> Enum.take(limit)

    values = for {k, v} <- values, selection = normalize.(v), into: %{}, do: {k, selection}

    if values == %{}, do: result, else: Map.put(result, key, values)
  end

  defp put_nested(result, _, _, _, _, _), do: result
end
