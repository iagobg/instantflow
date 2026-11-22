defmodule Instantflow.WorkflowCatalog.CorrectionHandoffs do
  @moduledoc "Validates a correction's recipient, participant surface and return path at publication."
  alias Instantflow.WorkflowCatalog.ParticipantPages

  def validate(definition) do
    errors =
      for edge <- definition["transitions"],
          handoff = edge["handoff"],
          message = problem(definition, edge, handoff),
          do: "transitions.#{edge["key"]}.handoff: #{message}"

    if errors == [], do: :ok, else: {:error, errors}
  end

  def recipient?(%{"scope" => "participant", "relationship" => relationship}, relationship),
    do: true

  def recipient?(_, _), do: false

  # The ticket stores the originating stage. Sharing a correction stage would
  # make an alternate participant's return eligible in the runtime.
  def dedicated_stage?(definition, stage_key, correction_key \\ nil, resubmit_key \\ nil) do
    Enum.any?(
      definition["stages"],
      &(&1["key"] == stage_key and not &1["initial"] and not &1["terminal"])
    ) and
      Enum.all?(definition["transitions"], fn edge ->
        (edge["to"] != stage_key or edge["key"] == correction_key) and
          (edge["from"] != stage_key or edge["key"] == resubmit_key)
      end)
  end

  defp problem(d, edge, handoff) do
    relationship = Enum.find(d["participants"] || [], &(&1["key"] == handoff["relationship"]))
    page = ParticipantPages.find(d, handoff["page"])
    back = Enum.find(d["transitions"], &(&1["key"] == handoff["resubmit"]))

    cond do
      edge["kind"] != "correction" or edge["from"] == edge["to"] ->
        "selecione uma transição de correção entre duas etapas."

      not Enum.all?(edge["actors"], &(&1["scope"] in ~w(assigned_department workflow_department))) ->
        "atribua o pedido de correção à equipe de um departamento."

      is_nil(relationship) ->
        "selecione um vínculo de participante declarado."

      is_nil(page) or not page["participant"]["status"] ->
        "selecione uma página de participação que exiba a etapa atual."

      is_nil(back) or back["kind"] != "resubmission" or back["from"] != edge["to"] or
          back["to"] != edge["from"] ->
        "o reenvio deve voltar da etapa de correção à etapa que solicitou a alteração."

      not dedicated_stage?(d, edge["to"], edge["key"], back["key"]) ->
        "use uma etapa de correção exclusiva, com uma entrada e um reenvio."

      back["key"] not in page["participant"]["actions"] ->
        "libere a ação de reenvio na página selecionada."

      not Enum.all?(back["actors"], &recipient?(&1, relationship["key"])) ->
        "autorize o reenvio apenas para o vínculo selecionado."

      not Enum.any?(back["actors"], fn actor ->
        actor in page["participant"]["audience"] and
          actor["role"] in page["participant"]["visibility_roles"] and
            actor["role"] in relationship["candidate_roles"]
      end) ->
        "o papel do destinatário deve ter acesso à página, ao vínculo e ao reenvio."

      true ->
        nil
    end
  end
end
