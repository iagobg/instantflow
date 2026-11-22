defmodule InstantflowWeb.AssignmentAuthoringComponents do
  @moduledoc "Section assignment controls in the process builder."
  use InstantflowWeb, :html

  alias InstantflowWeb.ActorSelectorComponents

  attr :form, :any, required: true
  attr :choices, :map, required: true
  attr :stages, :list, required: true
  attr :custom_managers, :boolean, required: true

  def section(assigns) do
    ~H"""
    <fieldset id="section-assignment">
      <legend>Responsável por registro</legend>
      <.input
        field={@form[:assignment_enabled]}
        type="checkbox"
        label="Escolher uma pessoa responsável em cada registro"
      />
      <div :if={@form[:assignment_enabled].value in [true, "true"]} id="section-assignment-settings">
        <ActorSelectorComponents.selector
          field={@form[:assignment_managers]}
          multiple
          required={!@custom_managers}
          label="Quem pode atribuir ou substituir a pessoa"
          choices={@choices}
          source={:managers}
        />
        <p :if={@custom_managers}>
          As regras adicionais de atribuição deste modelo são mantidas ao editar os departamentos.
        </p>
        <ActorSelectorComponents.selector
          field={@form[:assignee_role]}
          label="Papel da pessoa elegível"
          prompt="Selecione um papel"
          choices={@choices}
          source={:roles}
          required
        />
        <ActorSelectorComponents.selector
          field={@form[:assignee_department]}
          label="Departamento da pessoa elegível"
          prompt="Selecione um departamento"
          choices={@choices}
          source={:departments}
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
