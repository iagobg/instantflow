defmodule Instantflow.Collaboration.Presence do
  @moduledoc "Advisory editing presence. No values, locks, or client-supplied identities."
  use Phoenix.Presence, otp_app: :instantflow, pubsub_server: Instantflow.PubSub
  import Ecto.Query
  alias Instantflow.{Access, Repo, Tenant}
  alias Instantflow.Identity.{Membership, User}
  alias Instantflow.WorkflowCatalog.{Retirement, Version}
  alias Instantflow.WorkflowRuntime.{AccessFacts, ParticipantPolicy, Policy, Ticket}
  @peer_batch_size 250
  @publication_interval 15
  @idle_timeout_seconds 45

  def idle_timeout_ms, do: :timer.seconds(@idle_timeout_seconds)

  def stop_editing(scope, ticket_id),
    do: untrack(self(), topic(scope.organization_id, ticket_id), to_string(scope.id))

  def heartbeat(scope, ticket_id, section) do
    case project(scope, ticket_id, section) do
      {:ok, projection} ->
        {:ok, projection}

      error ->
        stop_editing(scope, ticket_id)
        error
    end
  end

  def editors(scope, data) do
    case project(scope, data.ticket.id) do
      {:ok, projection} -> projection.editors
      _ -> []
    end
  end

  @doc false
  def editors_in_context(context, id) do
    scope = Tenant.context_scope!(context)
    {ticket, version} = Instantflow.WorkflowRuntime.RecordRead.fetch!(context, id)
    facts = Instantflow.WorkflowRuntime.RecordRead.facts!(context, id)

    keys =
      version.definition["sections"]
      |> Enum.filter(&Policy.section?(scope, ticket, version, &1, :read, facts))
      |> Enum.map(& &1["key"])

    if keys == [] or Retirement.retired?(version.id),
      do: [],
      else: authorized_editors(scope, ticket, version, keys)
  end

  @doc "Current presence and access shape, without section values, history, files or control directories."
  def project(scope, ticket_id, active_section \\ nil) do
    Tenant.read(
      scope,
      fn fresh ->
        ticket = Repo.get(Ticket, ticket_id) || Repo.rollback(:not_found)
        version = Repo.get!(Version, ticket.workflow_version_id)
        facts = Map.fetch!(AccessFacts.load([fresh], ticket, version), fresh.id)
        sections = version.definition["sections"]

        readable =
          Enum.filter(sections, &Policy.section?(fresh, ticket, version, &1, :read, facts))

        if readable == [], do: Repo.rollback(:forbidden)
        archived? = Retirement.retired?(version.id)

        editable =
          readable
          |> Enum.filter(
            &(not archived? and Policy.section?(fresh, ticket, version, &1, :edit, facts))
          )
          |> Enum.map(& &1["key"])

        if active_section do
          unless active_section in editable, do: Repo.rollback(:forbidden)
          touch(fresh, topic(fresh.organization_id, ticket.id), :section, active_section)
        end

        keys = Enum.map(readable, & &1["key"])

        {:ok,
         %{
           authorization: Access.fingerprint(fresh),
           revision: ticket.revision,
           version_id: version.id,
           archived?: archived?,
           readable: keys,
           editable: editable,
           editors: if(archived?, do: [], else: authorized_editors(fresh, ticket, version, keys))
         }}
      end,
      {:error, :forbidden}
    )
  end

  defp touch(scope, topic, attribute, value) do
    key = to_string(scope.id)
    pid = self()
    now = System.system_time(:second)

    # Authorization has already been refreshed by project/3. Reuse only this
    # tab's recent liveness metadata, never its permission or peer projection.
    # A section change, missing entry or backwards clock jump publishes at once.
    current = Phoenix.Tracker.get_by_key(__MODULE__, topic, key) |> List.keyfind(pid, 0)

    case current do
      {^pid, %{^attribute => ^value, membership_id: member, seen_at: seen_at}}
      when member == scope.id and is_integer(seen_at) and seen_at <= now and
             now - seen_at < @publication_interval ->
        :ok

      _ ->
        meta = %{attribute => value, membership_id: scope.id, seen_at: now}

        case update(pid, topic, key, meta) do
          {:error, :nopresence} -> track(pid, topic, key, meta)
          result -> result
        end
    end
  end

  @doc false
  def participant_fields(_, _, _, _, [], _), do: MapSet.new()

  def participant_fields(scope, ticket, version, page, editable, active_ref) do
    topic = participant_topic(scope.organization_id, ticket.id, page["key"])
    if active_ref in editable, do: touch(scope, topic, :field, active_ref)

    own_ref =
      case Phoenix.Tracker.get_by_key(__MODULE__, topic, to_string(scope.id))
           |> List.keyfind(self(), 0) do
        {_, meta} -> meta.phx_ref
        nil -> nil
      end

    sections = Map.new(version.definition["sections"], &{&1["key"], &1})

    recent(topic, :field, editable, own_ref)
    |> project_peers(scope, ticket, version, fn query -> Repo.all(query) end, fn member,
                                                                                 facts,
                                                                                 metas ->
      if ParticipantPolicy.allowed?(member, ticket, version, page, facts) do
        for meta <- metas,
            section = sections[hd(String.split(meta.field, "."))],
            Policy.section?(member, ticket, version, section, :read, facts),
            Policy.section?(member, ticket, version, section, :edit, facts),
            do: meta.field
      else
        []
      end
    end)
    |> MapSet.new()
  end

  defp authorized_editors(scope, ticket, version, visible) do
    topic(scope.organization_id, ticket.id)
    |> recent(:section, visible, nil)
    |> project_peers(scope, ticket, version, &named_members/1, fn member, facts, metas ->
      for meta <- metas,
          section = Enum.find(version.definition["sections"], &(&1["key"] == meta.section)),
          Policy.section?(member, ticket, version, section, :read, facts),
          Policy.section?(member, ticket, version, section, :edit, facts),
          do: %{section: meta.section, name: member.user.name, user_id: member.user_id}
    end)
    |> Enum.uniq_by(&{&1.section, &1.user_id})
  end

  defp recent(topic, attribute, visible, excluded_ref) do
    cutoff = System.system_time(:second) - @idle_timeout_seconds

    topic
    |> list()
    |> Enum.flat_map(fn {_key, %{metas: metas}} -> metas end)
    |> Enum.filter(fn
      %{^attribute => value, membership_id: id, seen_at: time, phx_ref: ref}
      when is_integer(id) and id > 0 and id < 9_223_372_036_854_775_807 and is_integer(time) ->
        value in visible and time > cutoff and ref != excluded_ref

      _ ->
        false
    end)
    |> Enum.uniq_by(&{&1.membership_id, Map.fetch!(&1, attribute)})
    |> Enum.group_by(& &1.membership_id)
  end

  defp named_members(query) do
    Repo.all(from [m, u] in query, select: {m, u.name})
    |> Enum.map(fn {member, name} -> %{member | user: %User{id: member.user_id, name: name}} end)
  end

  defp project_peers(metas, scope, ticket, version, load_members, project) do
    metas
    |> Map.keys()
    |> Enum.sort()
    |> Enum.chunk_every(@peer_batch_size)
    |> Enum.flat_map(fn ids ->
      query =
        from m in Membership,
          join: u in User,
          on: u.id == m.user_id,
          where:
            m.organization_id == ^scope.organization_id and m.id in ^ids and m.active and u.active,
          order_by: m.id

      members = load_members.(query)

      grants =
        members
        |> Enum.reject(&(&1.id == scope.id))
        |> Access.load_many()
        |> Map.new(&{&1.id, &1.grants})

      members =
        Enum.map(members, fn m ->
          %{m | grants: if(m.id == scope.id, do: scope.grants, else: Map.get(grants, m.id, []))}
        end)

      facts = AccessFacts.load(members, ticket, version)
      Enum.flat_map(members, &project.(&1, facts[&1.id], Map.fetch!(metas, &1.id)))
    end)
  end

  def participant_topic(org_id, ticket_id, page_key),
    do: topic(org_id, ticket_id) <> ":participant:" <> page_key

  def topic(organization_id, ticket_id),
    do: "organization:#{organization_id}:ticket:#{ticket_id}:presence"
end
