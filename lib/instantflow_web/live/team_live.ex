defmodule InstantflowWeb.TeamLive do
  use InstantflowWeb, :live_view
  alias Instantflow.{Access, Identity}
  alias Instantflow.Access.Role
  alias Instantflow.Identity.{Department, Invitation}
  import InstantflowWeb.ActorSelectorComponents, only: [membership_role_label: 1]

  def mount(_params, _session, socket) do
    if Identity.admin?(socket.assigns.current_scope) do
      scope = socket.assigns.current_scope

      if connected?(socket) do
        Phoenix.PubSub.subscribe(Instantflow.PubSub, Identity.department_topic(scope))

        Phoenix.PubSub.subscribe(
          Instantflow.PubSub,
          Identity.members_topic(scope.organization_id)
        )

        Phoenix.PubSub.subscribe(Instantflow.PubSub, Access.roles_topic(scope))
      end

      {:ok,
       socket
       |> assign(
         page_title: "Equipe",
         code: nil,
         expires_at: nil,
         grant_form: to_form(%{}, as: :grant),
         editing_role: nil,
         role_form: to_form(Role.changeset(%Role{}, %{})),
         permission_options: Role.permission_options(),
         department_form: to_form(Department.changeset(%Department{}, %{})),
         form: to_form(Invitation.changeset(%Invitation{}, %{}))
       )
       |> stream_configure(:organization_roles, dom_id: &("organization-role-" <> &1.key))
       |> refresh_roles()
       |> refresh_departments()}
    else
      {:ok,
       socket
       |> put_flash(:error, "Apenas administradores podem gerenciar a equipe.")
       |> push_navigate(to: ~p"/o/#{socket.assigns.current_scope.organization.slug}")}
    end
  end

  def handle_event("edit-role", %{"key" => key}, socket) do
    case Enum.find(Access.list_roles(socket.assigns.current_scope), &(&1.key == key)) do
      nil ->
        {:noreply, put_flash(socket, :error, "Papel indisponível.")}

      role ->
        {:noreply,
         assign(socket, editing_role: role, role_form: to_form(Role.changeset(role, %{})))}
    end
  end

  def handle_event("cancel-role-edit", _, socket), do: {:noreply, new_role_form(socket)}

  def handle_event(event, %{"role" => params}, socket)
      when event in ["create-role", "update-role"] do
    scope = socket.assigns.current_scope

    permissions = params["permissions"] |> List.wrap() |> Enum.reject(&(&1 == ""))
    attrs = Map.put(params, "permissions", permissions)

    result =
      case {event, socket.assigns.editing_role, attrs["key"]} do
        {"create-role", nil, nil} ->
          Access.create_role(scope, attrs)

        {"update-role", %Role{key: key}, key} ->
          Access.update_role(scope, key, attrs)

        _ ->
          {:error, :conflict}
      end

    case result do
      {:ok, role} ->
        {:noreply, socket |> new_role_form() |> put_flash(:info, "Papel #{role.name} salvo.")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :role_form, to_form(changeset))}

      {:error, :conflict} ->
        {:noreply,
         socket
         |> assign(
           :role_form,
           to_form(Role.changeset(socket.assigns.editing_role || %Role{}, attrs))
         )
         |> put_flash(
           :error,
           "Outra pessoa alterou este papel. Reabra a edição para revisar a versão atual."
         )}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Seu acesso a este papel mudou.")}
    end
  end

  def handle_event("create-department", %{"department" => params}, socket) do
    case Identity.create_department(socket.assigns.current_scope, params) do
      {:ok, department} ->
        {:noreply,
         socket
         |> assign(:department_form, to_form(Department.changeset(%Department{}, %{})))
         |> put_flash(:info, "Departamento #{department.name} criado.")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :department_form, to_form(changeset))}

      {:error, reason} when reason in [:forbidden, :unavailable] ->
        {:noreply,
         socket
         |> put_flash(:error, "Apenas administradores podem criar departamentos.")
         |> push_navigate(to: ~p"/o/#{socket.assigns.current_scope.organization.slug}")}
    end
  end

  def handle_event("grant", %{"grant" => params}, socket) do
    with {member_id, ""} <- Integer.parse(params["membership_id"] || ""),
         {department_id, ""} <- Integer.parse(params["department_id"] || ""),
         {:ok, _} <-
           Access.grant(socket.assigns.current_scope, member_id, department_id, params["role"]) do
      {:noreply,
       socket
       |> put_flash(:info, "Permissão local concedida.")
       |> stream(:staff, Identity.list_staff(socket.assigns.current_scope), reset: true)}
    else
      _ -> {:noreply, put_flash(socket, :error, "Não foi possível alterar esta permissão.")}
    end
  end

  def handle_event("revoke-grant", %{"id" => id}, socket) do
    with {id, ""} <- Integer.parse(id),
         {:ok, _} <- Access.revoke(socket.assigns.current_scope, id) do
      {:noreply,
       socket
       |> put_flash(:info, "Permissão local removida.")
       |> stream(:staff, Identity.list_staff(socket.assigns.current_scope), reset: true)}
    else
      _ -> {:noreply, put_flash(socket, :error, "Não foi possível alterar esta permissão.")}
    end
  end

  def handle_event("revoke-member", %{"id" => id}, socket) do
    with {id, ""} <- Integer.parse(id),
         {:ok, _} <- Identity.revoke(socket.assigns.current_scope, id) do
      {:noreply,
       socket
       |> put_flash(:info, "Acesso à organização revogado.")
       |> stream(:staff, Identity.list_staff(socket.assigns.current_scope), reset: true)}
    else
      _ -> {:noreply, put_flash(socket, :error, "Não foi possível revogar este acesso.")}
    end
  end

  def handle_event("invite", %{"invitation" => params}, socket) do
    case Identity.invite(socket.assigns.current_scope, params) do
      {:ok, result} ->
        {:noreply,
         assign(socket,
           code: result.token,
           expires_at:
             Instantflow.LocalTime.format(
               result.invitation.expires_at,
               socket.assigns.current_scope.organization.timezone
             ),
           form: to_form(Invitation.changeset(%Invitation{}, %{}))
         )}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, form: to_form(changeset), code: nil)}

      {:error, :forbidden} ->
        {:noreply,
         socket
         |> put_flash(:error, "Seu acesso foi alterado. Entre novamente.")
         |> push_navigate(to: ~p"/entrar")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Selecione um departamento válido.")}
    end
  end

  def handle_info(:departments_changed, socket), do: {:noreply, refresh_departments(socket)}

  def handle_info(:members_changed, socket), do: {:noreply, refresh_staff(socket)}

  def handle_info(:roles_changed, socket) do
    {:noreply, socket |> refresh_roles() |> refresh_staff()}
  end

  defp new_role_form(socket),
    do: assign(socket, editing_role: nil, role_form: to_form(Role.changeset(%Role{}, %{})))

  defp refresh_roles(socket) do
    roles = Access.list_roles(socket.assigns.current_scope)

    socket
    |> assign(
      role_options: Enum.map(roles, &{&1.name, &1.key}),
      role_names: Map.new(roles, &{&1.key, &1.name})
    )
    |> stream(:organization_roles, roles, reset: true)
  end

  defp refresh_departments(socket) do
    scope = socket.assigns.current_scope

    socket
    |> assign(:departments, Identity.department_options(scope))
    |> refresh_staff()
  end

  defp refresh_staff(socket),
    do: stream(socket, :staff, Identity.list_staff(socket.assigns.current_scope), reset: true)

  defp department_label(departments, id),
    do: Enum.find_value(departments, "", fn {label, key} -> if key == id, do: label end)

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} navigation={@workspace_navigation}>
      <div id="team-directory">
        <header class="directory-heading">
          <h1>Equipe e convites</h1>
        </header>
        <details id="team-departments" phx-mounted={JS.ignore_attributes("open")}>
          <summary>Criar departamento</summary>
          <.form for={@department_form} id="department-form" phx-submit="create-department">
            <.input
              field={@department_form[:name]}
              label="Nome do departamento"
              required
              maxlength="120"
            />
            <button id="create-department" class="btn primary" phx-disable-with="Criando…">Criar departamento</button>
          </.form>
        </details>
        <details id="team-roles" phx-mounted={JS.ignore_attributes("open")}>
          <summary>Papéis da organização</summary>
          <p>
            Crie um papel, como Preparador ou Revisor, e atribua-o às pessoas no departamento correspondente.
            Em <.link navigate={~p"/o/#{@current_scope.organization.slug}/modelos"}>Modelos de fluxo</.link>,
            escolha quais papéis podem iniciar, editar ou aprovar cada solicitação.
          </p>
          <.form
            for={@role_form}
            id={if(@editing_role, do: "edit-role-form", else: "role-form")}
            phx-submit={if(@editing_role, do: "update-role", else: "create-role")}
            phx-mounted={@editing_role && JS.focus(to: "#role_name")}
          >
            <input :if={@editing_role} type="hidden" name="role[key]" value={@editing_role.key} />
            <input
              :if={@editing_role}
              type="hidden"
              name="role[revision]"
              value={@editing_role.revision}
            />
            <h3>{if @editing_role, do: "Editar papel", else: "Criar papel"}</h3>
            <.input field={@role_form[:name]} label="Nome do papel" required maxlength="120" />
            <.input
              field={@role_form[:permissions]}
              type="select"
              multiple
              label="Permissões adicionais de finanças e cálculos (opcional)"
              options={@permission_options}
            />
            <button
              id={if(@editing_role, do: "save-role", else: "create-role")}
              class="btn primary"
              phx-disable-with="Salvando…"
            >{if @editing_role, do: "Salvar alterações", else: "Criar papel"}</button>
            <button
              :if={@editing_role}
              type="button"
              id="cancel-role-edit"
              class="btn"
              phx-click="cancel-role-edit"
            >
              Cancelar edição
            </button>
          </.form>
          <div id="organization-roles" phx-update="stream">
            <article :for={{id, role} <- @streams.organization_roles} id={id} class="member-grant">
              <div>
                <strong>{role.name}</strong>
                <small :if={role.permissions != []} class="role-permissions">
                  {for({label, key} <- @permission_options, key in role.permissions, do: label)
                  |> Enum.join(" · ")}
                </small>
              </div>
              <button
                type="button"
                id={"edit-role-#{role.key}"}
                class="btn"
                aria-label={"Editar papel #{role.name}"}
                phx-click={JS.push("edit-role") |> JS.focus(to: "#role_name")}
                phx-value-key={role.key}
              >Editar</button>
            </article>
          </div>
        </details>
        <details id="team-invitation" phx-mounted={JS.ignore_attributes("open")}>
          <summary>Convidar uma pessoa</summary>
          <p>Envio simulado. O código vale por 48 horas e pode ser usado uma única vez.</p>
          <.form for={@form} id="invite-form" phx-submit="invite">
            <.input
              field={@form[:email]}
              type="email"
              label="E-mail institucional"
              required
              maxlength="160"
            /><.input
              name="invitation[department_id]"
              id="invitation_department_id"
              type="select"
              label="Departamento"
              options={@departments}
              prompt="Selecione um departamento"
              value=""
              required
            /><.input
              field={@form[:role]}
              type="select"
              label="Perfil de acesso"
              options={[
                {"Colaborador", "staff"},
                {"Administrador", "admin"},
                {"Participante externo", "external"}
              ]}
              required
            /><button id="create-invite" class="btn primary" phx-disable-with="Gerando convite…">Gerar convite</button>
          </.form><div :if={@code} id="invitation-result" role="status" class="code-result">
            <strong>Convite criado</strong><p>
              Compartilhe este código no ambiente de teste. Nenhum e-mail foi enviado.
            </p><p>Válido até {@expires_at}.</p><code id="invitation-code">{@code}</code><.link href={
              ~p"/convite"
            }>Abrir aceitação de convite <.icon name="hero-arrow-right" /></.link>
          </div>
        </details>
        <h2>Pessoas da organização</h2>
        <div id="staff" phx-update="stream">
          <article :for={{id, member} <- @streams.staff} id={id}>
            <details
              id={"permissions-#{member.id}"}
              name="team-permissions"
              phx-mounted={JS.ignore_attributes("open")}
            >
              <summary>
                <span class="member-identity"><strong>{member.user.name}</strong><small>{member.user.email}</small></span>
                <span class="member-role">
                  {member.department.name} · {membership_role_label(member.role)}
                  <strong :if={!member.active or !member.user.active}>Acesso inativo</strong>
                </span>
                <span class="member-count">{length(member.grants)} {if length(member.grants) == 1,
                  do: "permissão",
                  else: "permissões"} <.icon name="hero-chevron-down" /></span>
              </summary>
              <div class="member-editor">
                <h3>Permissões de {member.user.name}</h3>
                <p :if={member.grants == []}>Nenhuma permissão local.</p>
                <div :for={grant <- member.grants} id={"grant-#{grant.id}"} class="member-grant">
                  <% department = department_label(@departments, grant.department_id) %>
                  <% role = Map.get(@role_names, grant.role, "Papel da organização") %>
                  <span>{department} · <strong>{role}</strong></span>
                  <button
                    type="button"
                    class="btn"
                    phx-click="revoke-grant"
                    phx-value-id={grant.id}
                    aria-label={"Remover #{role} de #{member.user.name} em #{department}"}
                    data-confirm={"Remover a permissão #{role} de #{member.user.name} em #{department}?"}
                  >Remover</button>
                </div>
                <.form
                  :if={member.active}
                  for={@grant_form}
                  id={"grant-form-#{member.id}"}
                  phx-submit="grant"
                  class="grant-fields"
                >
                  <input type="hidden" name="grant[membership_id]" value={member.id} />
                  <.input
                    field={@grant_form[:department_id]}
                    id={"grant-department-#{member.id}"}
                    label="Departamento"
                    type="select"
                    options={@departments}
                    prompt="Selecione"
                    required
                  />
                  <.input
                    field={@grant_form[:role]}
                    id={"grant-role-#{member.id}"}
                    label="Papel no departamento"
                    type="select"
                    options={@role_options}
                    prompt={
                      if(@role_options == [],
                        do: "Crie o primeiro papel da organização",
                        else: "Selecione"
                      )
                    }
                    required
                  />
                  <button
                    id={"grant-access-#{member.id}"}
                    class="btn"
                    disabled={@role_options == []}
                    phx-disable-with="Concedendo…"
                  >Conceder permissão</button>
                </.form>
                <button
                  :if={member.active and member.id != @current_scope.id}
                  id={"revoke-member-#{member.id}"}
                  class="btn"
                  phx-click="revoke-member"
                  phx-value-id={member.id}
                  data-confirm={"Revogar o acesso de #{member.user.name} à organização?"}
                >Revogar acesso à organização</button>
              </div>
            </details>
          </article>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
