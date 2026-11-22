defmodule Instantflow.WorkflowRuntime.FamilyCorrections do
  @moduledoc "Family-facing instructions for an enrollment's current correction and resubmission."
  import Ecto.Query
  alias Instantflow.Repo
  alias Instantflow.WorkflowCatalog.ParticipantPages
  alias Instantflow.WorkflowRuntime.{Event, Policy}

  def requested?(version, %{
        "kind" => "correction",
        "from" => review,
        "to" => correction
      }) do
    Enum.any?(ParticipantPages.pages(version.definition), fn page ->
      Enum.any?(return_edges(version, page, correction, review))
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
    spec = page["participant"]

    with true <-
           Enum.any?(
             spec["audience"],
             &(family?(&1) && Policy.actor?(scope, ticket, version, &1))
           ),
         edge when not is_nil(edge) <-
           Enum.find(return_edges(version, page, ticket.stage, review), fn edge ->
             Policy.transition?(scope, ticket, version, edge) and
               Enum.any?(
                 edge["actors"],
                 &(family?(&1) && Policy.actor?(scope, ticket, version, &1))
               )
           end) do
      # A save, upload or assignment may follow the transition. Resolve the latest
      # actual stage transition, including legacy cycles with no public instruction.
      keys = Enum.map(version.definition["transitions"], & &1["key"])

      latest =
        Repo.one(
          from e in Event,
            where: e.ticket_id == ^ticket.id and e.operation in ^keys,
            order_by: [desc: e.revision],
            limit: 1,
            select: {e.operation, fragment("?->>'family_instruction'", e.details)}
        )

      with {operation, instruction} <- latest,
           %{"kind" => "correction", "from" => ^review, "to" => to} when to == ticket.stage <-
             Enum.find(version.definition["transitions"], &(&1["key"] == operation)) do
        %{instruction: instruction, resubmit: edge["key"]}
      else
        _ -> nil
      end
    else
      _ -> nil
    end
  end

  def current(_, _, _, _), do: nil

  defp return_edges(version, page, from, to) do
    spec = page["participant"]

    if spec["status"] and Enum.any?(spec["audience"], &family?/1) do
      Enum.filter(version.definition["transitions"], fn edge ->
        edge["kind"] == "resubmission" and edge["from"] == from and edge["to"] == to and
          edge["key"] in spec["actions"] and Enum.any?(edge["actors"], &family?/1)
      end)
    else
      []
    end
  end

  defp family?(%{"scope" => "participant", "relationship" => "family"}), do: true
  defp family?(_), do: false
end
