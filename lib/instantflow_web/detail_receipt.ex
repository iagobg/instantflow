defmodule InstantflowWeb.DetailReceipt do
  @moduledoc "A tab can ask whether its submitted detail forms committed without replaying their values."
  import Ecto.Query
  alias Instantflow.{Repo, Tenant}
  alias Instantflow.WorkflowCatalog.Version
  alias Instantflow.WorkflowCatalog.ParticipantPages, as: Contract

  alias Instantflow.WorkflowRuntime.{
    AccessFacts,
    Event,
    ParticipantPolicy,
    Policy,
    Receipt,
    Ticket
  }

  alias InstantflowWeb.Endpoint

  @salt "detail-form-receipt-v1"

  def reference(scope, id, surface, subject, key) do
    Phoenix.Token.encrypt(
      Endpoint,
      @salt,
      {scope.organization_id, scope.id, id, surface, subject, key}
    )
  end

  def scope_key(scope, id, :staff), do: "#{scope.organization_id}/#{scope.id}/#{id}/staff"

  def scope_key(scope, id, {:participant, workflow, page}),
    do: "#{scope.organization_id}/#{scope.id}/#{id}/participant/#{workflow}/#{page}"

  def command_key(params, scope, id, surface, subject, fallback) do
    case verified(params["detail_receipt"], scope, id, surface) do
      {:ok, {^subject, key}} -> key
      _ -> fallback
    end
  end

  def settled(socket, %{"detail_receipt" => token})
      when is_binary(token) and byte_size(token) <= 2048 do
    Phoenix.LiveView.push_event(socket, "detail-command-settled", %{token: token})
  end

  def settled(socket, _), do: socket

  def confirmed(scope, id, surface, tokens) when is_list(tokens) do
    entries =
      for token <- Enum.take(tokens, 25),
          {:ok, {subject, key}} <- [verified(token, scope, id, surface)],
          do: {token, subject, key}

    if entries == [], do: [], else: Tenant.read(scope, &read(&1, id, surface, entries), [])
  end

  def confirmed(_, _, _, _), do: []

  defp verified(token, scope, id, surface) when is_binary(token) and byte_size(token) <= 2048 do
    with {:ok, {org, member, ^id, ^surface, subject, key}} <-
           Phoenix.Token.decrypt(Endpoint, @salt, token, max_age: :infinity),
         true <- org == scope.organization_id && member == scope.id do
      {:ok, {subject, key}}
    else
      _ -> :error
    end
  end

  defp verified(_, _, _, _), do: :error

  defp read(scope, id, surface, entries) do
    with %Ticket{} = ticket <- Repo.get(Ticket, id),
         pin = Repo.get!(Version, ticket.workflow_version_id),
         facts = AccessFacts.load([scope], ticket, pin)[scope.id],
         true <- Policy.discover?(scope, ticket, pin, facts),
         {:ok, page} <- admitted(scope, ticket, pin, surface) do
      keys = Enum.map(entries, &elem(&1, 2))

      receipts =
        Repo.all(
          from r in Receipt,
            join: e in Event,
            on:
              e.ticket_id == r.ticket_id and e.actor_id == r.actor_id and
                e.revision == fragment("(?->>'revision')::bigint", r.result),
            where:
              r.ticket_id == ^id and r.actor_id == ^scope.user_id and
                r.organization_id == ^scope.organization_id and r.key in ^keys,
            select: {r.key, r.operation, e.operation}
        )
        |> MapSet.new()

      for {token, subject, key} <- entries,
          allowed?(scope, ticket, pin, facts, page, receipts, subject, key),
          do: token
    else
      _ -> []
    end
  end

  defp admitted(scope, _, pin, :staff) do
    if Contract.pages(pin.definition) == [] || ParticipantPolicy.staff_workspace?(scope, pin),
      do: {:ok, :staff}
  end

  defp admitted(scope, ticket, pin, {:participant, workflow, key}) do
    page = Contract.find(pin.definition, key)

    if ticket.workflow_id == workflow && page &&
         ParticipantPolicy.allowed?(scope, ticket, pin, page),
       do: {:ok, page}
  end

  defp allowed?(scope, ticket, pin, facts, page, receipts, {:save, ref}, key) do
    section_key = if page == :staff, do: ref, else: hd(String.split(ref, "."))
    section = Enum.find(pin.definition["sections"], &(&1["key"] == section_key))

    section && (page == :staff || ref in page["participant"]["fields"]) &&
      Policy.section?(scope, ticket, pin, section, :read, facts) &&
      MapSet.member?(receipts, {key, "save_section", "save:" <> section_key})
  end

  defp allowed?(_, _, _, _, page, receipts, :transition, key) do
    Enum.any?(receipts, fn
      {^key, "transition", edge} -> page == :staff || edge in page["participant"]["actions"]
      _ -> false
    end)
  end
end
