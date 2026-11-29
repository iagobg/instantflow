defmodule Instantflow.WorkflowRuntime.FamilyCorrections do
  @moduledoc "Participant-facing instructions for the current correction and its declared return path."
  import Ecto.Query
  alias Instantflow.Repo
  alias Instantflow.WorkflowCatalog.{CorrectionHandoffs, ParticipantPages}
  alias Instantflow.WorkflowRuntime.{Event, Policy}

  def requested?(_version, %{"kind" => "correction", "handoff" => %{}}), do: true

  def requested?(version, %{
        "kind" => "correction",
        "from" => review,
        "to" => correction
      }) do
    Enum.any?(ParticipantPages.pages(version.definition), fn page ->
      Enum.any?(return_edges(version, page, correction, review, "family"))
    end)
  end

  def requested?(_, _), do: false

  def details!(version, edge, instruction) do
    if requested?(version, edge) do
      cond do
        is_nil(instruction) or (is_binary(instruction) and String.trim(instruction) == "") ->
          Repo.rollback(:family_instruction_required)

        is_binary(instruction) and String.length(instruction) <= 2000 ->
          %{"family_instruction" => String.trim(instruction)}

        true ->
          Repo.rollback(:invalid_family_instruction)
      end
    else
      if is_nil(instruction), do: %{}, else: Repo.rollback(:invalid_family_instruction)
    end
  end

  # Preserve the original receipt digest for commands that have no family instruction.
  def put_instruction(command, nil), do: command

  def put_instruction(command, instruction),
    do: Map.put(command, "family_instruction", instruction)

  def current(
        scope,
        %{return_stage: review} = ticket,
        version,
        page
      )
      when is_binary(review) do
    transitions = version.definition["transitions"]
    # A save may follow the handoff. Only the transition that actually opened
    # this cycle can release its instruction when routes share a pair of stages.
    with true <- page["participant"]["status"],
         {operation, instruction} <- latest_transition(ticket, transitions),
         %{"kind" => "correction", "from" => ^review, "to" => to} = correction
         when to == ticket.stage <- Enum.find(transitions, &(&1["key"] == operation)),
         {_, back} <-
           Enum.find(routes(version, page, correction), fn {relationship, back} ->
             Policy.transition?(scope, ticket, version, back) and
               Enum.all?([page["participant"]["audience"], back["actors"]], fn actors ->
                 Enum.any?(
                   actors,
                   &(CorrectionHandoffs.recipient?(&1, relationship) and
                       Policy.actor?(scope, ticket, version, &1))
                 )
               end)
           end) do
      result = %{instruction: instruction, resubmit: back["key"]}

      if correction["handoff"] do
        stage = Enum.find(version.definition["stages"], &(&1["key"] == review))
        Map.put(result, :review_label, stage["label"])
      else
        result
      end
    else
      _ -> nil
    end
  end

  def current(_, _, _, _), do: nil

  defp routes(version, page, %{"handoff" => handoff} = correction) do
    if handoff["page"] == page["key"] do
      relationship = handoff["relationship"]

      for back <- return_edges(version, page, correction["to"], correction["from"], relationship),
          back["key"] == handoff["resubmit"],
          do: {relationship, back}
    else
      []
    end
  end

  # Immutable versions predating explicit handoffs used the family relationship.
  defp routes(version, page, correction) do
    for back <- return_edges(version, page, correction["to"], correction["from"], "family"),
        do: {"family", back}
  end

  defp return_edges(version, page, from, to, relationship) do
    spec = page["participant"]
    recipient? = &CorrectionHandoffs.recipient?(&1, relationship)

    if spec["status"] and Enum.any?(spec["audience"], recipient?) do
      Enum.filter(version.definition["transitions"], fn edge ->
        edge["kind"] == "resubmission" and edge["from"] == from and edge["to"] == to and
          edge["key"] in spec["actions"] and Enum.any?(edge["actors"], recipient?)
      end)
    else
      []
    end
  end

  defp latest_transition(ticket, transitions) do
    keys = Enum.map(transitions, & &1["key"])

    Repo.one(
      from e in Event,
        where: e.ticket_id == ^ticket.id and e.operation in ^keys,
        order_by: [desc: e.revision],
        limit: 1,
        select: {e.operation, fragment("?->>'family_instruction'", e.details)}
    )
  end
end
