defmodule Instantflow.WorkflowCatalog.BudgetAuthoring do
  @moduledoc "Authoring for budget effects and their required transition controls."
  alias Instantflow.WorkflowCatalog.Definition

  def types do
    %{
      finance_operation: :string,
      account_binding: :string,
      amount_field: :string,
      quantity_field: :string,
      received_field: :string
    }
  end

  def form(item) do
    %{
      finance_operation: get_in(item, ["finance", "operation"]),
      account_binding: get_in(item, ["finance", "account_binding"]),
      amount_field: get_in(item, ["finance", "amount_field"]),
      quantity_field: get_in(item, ["finance", "quantity_field"]),
      received_field: get_in(item, ["finance", "received_field"])
    }
  end

  def apply_to(item, %{finance_operation: nil}, _), do: item

  def apply_to(item, v, old) do
    effect = %{"operation" => v.finance_operation, "account_binding" => v.account_binding}

    fields =
      case v.finance_operation do
        op when op in ~w(reserve post) ->
          %{"amount_field" => v.amount_field}

        "complete" ->
          %{"quantity_field" => v.quantity_field, "received_field" => v.received_field}

        op when op in ~w(release reverse) ->
          %{}
      end

    # Imported effects can carry optional audit fields. Keep them while editing
    # the same operation, and discard them when changing the operation.
    previous = if old && old["operation"] == v.finance_operation, do: old, else: %{}

    item
    |> Map.put("finance", previous |> Map.merge(effect) |> Map.merge(fields))
    |> Map.put("require_reason", item["require_reason"] or v.finance_operation == "reverse")
    |> Map.put(
      "finance_sensitive",
      item["finance_sensitive"] or v.finance_operation in ~w(reserve reverse)
    )
  end

  def validate(previous, effect, definition) do
    cond do
      effect != previous and effect["operation"] == "complete" and
          effect["quantity_field"] == effect["received_field"] ->
        {:error,
         {:invalid_definition,
          ["Selecione campos diferentes para a quantidade solicitada e a recebida."]}}

      effect != previous and not Definition.valid_finance?(effect, definition) ->
        {:error,
         {:invalid_definition,
          ["Selecione um vínculo de orçamento e campos compatíveis com a operação financeira."]}}

      true ->
        :ok
    end
  end
end
