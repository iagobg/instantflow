defmodule Instantflow.WorkflowRuntime.AccessFacts do
  @moduledoc """
  Bounded supporting facts for policy evaluation inside a tenant authorization gate.

  Callers supply current memberships/grants and pinned tickets from one version.
  Returned facts belong to this read and must not be reused as cached authority.
  """
  import Ecto.Query
  alias Instantflow.Repo
  alias Instantflow.Collaboration.{Assignment, Assignments}
  alias Instantflow.Participants.Relationship

  def load([], _ticket, _version), do: %{}

  def load(members, ticket, version) do
    Map.new(facts(members, [ticket.id], version), fn {{member, _}, facts} -> {member, facts} end)
  end

  def for_tickets(_scope, [], _version), do: %{}

  def for_tickets(scope, tickets, version) do
    Map.new(facts([scope], Enum.map(tickets, & &1.id), version), fn {{_, ticket}, facts} ->
      {ticket, facts}
    end)
  end

  defp facts(members, ticket_ids, version) do
    unless Repo.in_transaction?(),
      do: raise(ArgumentError, "Policy facts require a tenant authorization transaction")

    ids = Enum.map(members, & &1.id)
    declared = Enum.map(Map.get(version.definition, "participants", []), & &1["key"])
    assigned_sections = Enum.filter(version.definition["sections"], & &1["assignment"])

    relationships =
      if declared == [],
        do: %{},
        else:
          Repo.all(
            from r in Relationship,
              where:
                r.ticket_id in ^ticket_ids and r.workflow_id == ^version.workflow_id and
                  r.membership_id in ^ids and r.status == "verified" and not is_nil(r.verified_at) and
                  r.relationship in ^declared,
              select: {{r.membership_id, r.ticket_id}, r.relationship}
          )
          |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    assignments =
      if assigned_sections == [],
        do: %{},
        else:
          Repo.all(
            from a in Assignment,
              where: a.ticket_id in ^ticket_ids and a.membership_id in ^ids,
              select: {{a.membership_id, a.ticket_id}, a.section_key}
          )
          |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    for member <- members,
        ticket_id <- ticket_ids,
        key = {member.id, ticket_id},
        into: %{} do
      eligible =
        for section <- assigned_sections,
            section["key"] in Map.get(assignments, key, []),
            Assignments.eligible?(member, version, section["assignment"]),
            do: section["key"]

      {key, %{relationships: Map.get(relationships, key, []), assignments: eligible}}
    end
  end
end
