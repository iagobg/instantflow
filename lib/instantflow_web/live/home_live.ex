defmodule InstantflowWeb.HomeLive do
  use InstantflowWeb, :live_view

  def mount(_params, _session, socket), do: {:ok, assign(socket, :page_title, "Visão geral")}

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} navigation={@workspace_navigation}>
      <div class="page-heading">
        <div>
          <p class="eyebrow">{@current_scope.organization.name}</p>
          <h1>Visão geral</h1>
          <p>Olá, {@current_scope.user.name}.</p>
        </div>
      </div>
      <section class="card" aria-labelledby="welcome-title">
        <%= if @current_scope.role in ["external", "parent"] do %>
          <h2 id="welcome-title">Minhas participações</h2>
          <p>Acompanhe os registros compartilhados com você e envie as correções solicitadas.</p>
          <.link
            id="home-participation"
            navigate={~p"/o/#{@current_scope.organization.slug}/processos#participations-heading"}
            class="btn primary"
          >Abrir minhas participações <.icon name="hero-arrow-right" /></.link>
        <% else %>
          <h2 id="welcome-title">Processos da organização</h2>
          <p>Abra um processo para consultar os registros e as ações disponíveis para você.</p>
          <.link
            id="home-processes"
            navigate={~p"/o/#{@current_scope.organization.slug}/processos"}
            class="btn primary"
          >
            Abrir processos <.icon name="hero-arrow-right" />
          </.link>
          <.link
            :if={@current_scope.role == "admin"}
            id="home-templates"
            navigate={~p"/o/#{@current_scope.organization.slug}/modelos"}
            class="btn"
          >
            Criar ou adaptar um processo
          </.link>
        <% end %>
      </section>
    </Layouts.app>
    """
  end
end
