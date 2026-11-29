defmodule Instantflow.Presentation do
  @moduledoc "Portuguese labels and formatting for released workflow values."
  alias Instantflow.{LocalTime, Operations}

  def document_status("ready"), do: "Liberado"
  def document_status("quarantined"), do: "Em quarentena"
  def document_status("rejected"), do: "Recusado"
  def document_status("expired"), do: "Expirado"
  def document_status("deleted"), do: "Excluído"
  def document_status(_), do: "Situação indisponível"

  def message_status("pending"), do: "Pendente"
  def message_status("failed"), do: "Falhou"
  def message_status("succeeded"), do: "Concluída"
  def message_status("ambiguous"), do: "Aguardando conferência do resultado"
  def message_status(_), do: "Situação indisponível"

  def quarantine(true), do: "Confira o arquivo e registre se ele pode ser liberado."

  def quarantine(false),
    do:
      "A equipe responsável pela análise vai conferir o arquivo e liberar ou recusar o documento."

  # Published models can describe the input unit in the field label. Read surfaces show reais.
  def read_label(%{"type" => "money", "currency" => "BRL", "label" => label}) do
    String.replace(label, ~r/\s+(?:em centavos(?:\s*\(BRL\))?|\(centavos\))$/iu, " (BRL)")
  end

  def read_label(%{"label" => label}), do: label

  def datetime_labels(cells, zone) do
    instants =
      for {"datetime", value} <- cells,
          is_binary(value),
          match?({:ok, _, _}, DateTime.from_iso8601(value)),
          do: value

    LocalTime.format_many(instants, zone)
  end

  def value(type, value, datetimes \\ %{})
  def value(_, value, _) when value in [nil, "", []], do: "Não informado"

  def value(type, _, _) when type in ~w(attachment directory_reference),
    do: "Consulte no registro"

  def value("money", amount, _) when is_integer(amount), do: Operations.money(amount)
  def value("datetime", text, labels) when is_binary(text), do: Map.get(labels, text, text)

  def value("date", text, _) when is_binary(text) do
    case Date.from_iso8601(text) do
      {:ok, date} -> Calendar.strftime(date, "%d/%m/%Y")
      _ -> text
    end
  end

  def value(_, true, _), do: "Sim"
  def value(_, false, _), do: "Não"
  def value(_, text, _) when is_binary(text), do: text
  def value(_, number, _) when is_number(number), do: to_string(number)

  def value(_, list, _) when is_list(list),
    do: if(Enum.all?(list, &is_binary/1), do: Enum.join(list, ", "), else: "Não informado")

  def value(_, _, _), do: "Não informado"
end
