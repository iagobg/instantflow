defmodule InstantflowWeb.AssignmentAuthoringComponents do
  @moduledoc "Section assignment controls in the process builder."
  use InstantflowWeb, :html

  attr :form, :any, required: true
  attr :roles, :list, required: true
  attr :departments, :list, required: true
  attr :stages, :list, required: true
  attr :custom_managers, :boolean, required: true
  attr :fixed_department_options, :list, required: true

  def section(assigns) do
    assigned_department =
      Enum.map(assigns.roles, fn {label, key} ->
        {"#{label} · Departamento atribuído ao registro", key <> ":"}
      end)

    assigns =
      assign(assigns, :manager_options, assigns.fixed_department_options ++ assigned_department)

    ~H"""
    <fieldset id="section-assignment">
      <legend>Responsável por registro</legend>
      <.input
        field={@form[:assignment_enabled]}
        type="checkbox"
        label="Escolher uma pessoa responsável em cada registro"
      />
      <div :if={@form[:assignment_enabled].value in [true, "true"]} id="section-assignment-settings">
        <.input
          field={@form[:assignment_managers]}
          type="select"
          multiple
          required={!@custom_managers}
          label="Quem pode atribuir ou substituir a pessoa"
          options={@manager_options}
        />
        <p :if={@custom_managers}>
          As regras adicionais de atribuição deste modelo são mantidas ao editar os departamentos.
        </p>
        <.input
          field={@form[:assignee_role]}
          type="select"
          label="Papel da pessoa elegível"
          prompt="Selecione um papel"
          options={@roles}
          required
        />
        <.input
          field={@form[:assignee_department]}
          type="select"
          label="Departamento da pessoa elegível"
          prompt="Selecione um departamento"
          options={@departments}
          required
        />
        <.input
          field={@form[:assignment_stages]}
          type="select"
          multiple
          required
          label="Etapas em que a pessoa pode ser escolhida ou substituída"
          options={@stages}
        />
        <.input
          field={@form[:assignee_only]}
          type="checkbox"
          label="Reservar esta seção à pessoa atribuída"
        />
        <%= if @form[:assignee_only].value in [true, "true"] do %>
          <p id="section-assignment-privacy">
            Ao salvar, somente a pessoa atribuída poderá ler os campos desta seção. Essa escolha substitui as permissões anteriores da seção.
          </p>
          <.input
            field={@form[:assignee_edit_stages]}
            type="select"
            multiple
            label="Etapas em que a pessoa atribuída pode editar"
            options={@stages}
          />
        <% else %>
          <p>As permissões da seção definem quem pode ler e editar os campos.</p>
        <% end %>
      </div>
    </fieldset>
    """
  end
end
