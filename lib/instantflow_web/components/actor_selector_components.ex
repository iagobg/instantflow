defmodule InstantflowWeb.ActorSelectorComponents do
  @moduledoc "Builder inputs for choosing declared roles, departments and scoped actors."
  use InstantflowWeb, :html

  def membership_role_label("admin"), do: "Administrador"
  def membership_role_label("staff"), do: "Colaborador"
  def membership_role_label("parent"), do: "Responsável"
  def membership_role_label("external"), do: "Participante externo"

  attr :field, Phoenix.HTML.FormField, required: true
  attr :label, :string, required: true
  attr :choices, :map, required: true
  attr :source, :atom, values: [:roles, :departments, :fixed, :managers], required: true
  attr :multiple, :boolean, default: false
  attr :required, :boolean, default: false
  attr :prompt, :string, default: nil

  def selector(assigns) do
    options =
      case assigns.source do
        :managers -> assigns.choices.fixed ++ assigns.choices.assigned
        source -> Map.fetch!(assigns.choices, source)
      end

    assigns = assign(assigns, :options, options)

    ~H"""
    <.input
      type="select"
      field={@field}
      label={@label}
      options={@options}
      multiple={@multiple}
      required={@required}
      prompt={@prompt}
    />
    """
  end

  attr :form, :any, required: true
  attr :choices, :map, required: true
  attr :relationships, :list, required: true
  attr :assignments, :list, required: true
  attr :stages, :list, required: true

  def section_access(assigns) do
    ~H"""
    <fieldset id="section-access-permissions">
      <legend>Permissão de seção</legend>
      <.selector
        field={@form[:role]}
        label="Papel"
        choices={@choices}
        source={:roles}
        prompt="Selecione um papel"
        required
      />
      <.input
        field={@form[:scope]}
        type="select"
        label="Escopo"
        options={[
          {"Próprio solicitante", "requester"},
          {"Departamento atribuído ao registro", "assigned_department"},
          {"Departamento fixo do fluxo", "workflow_department"},
          {"Participante com vínculo verificado", "participant"},
          {"Pessoa atribuída", "assigned_user"}
        ]}
      />
      <.selector
        :if={@form[:scope].value == "workflow_department"}
        field={@form[:department_binding]}
        label="Departamento do escopo fixo"
        choices={@choices}
        source={:departments}
        prompt="Selecione um departamento"
        required
      />
      <.input
        :if={@form[:scope].value == "participant"}
        field={@form[:relationship]}
        label="Vínculo verificado do participante"
        type="select"
        options={@relationships}
        prompt="Selecione um relacionamento"
        required
      />
      <p :if={@form[:scope].value == "participant" && @relationships == []}>
        Configure primeiro um relacionamento verificado neste processo.
      </p>
      <.input
        :if={@form[:scope].value == "assigned_user"}
        field={@form[:assignment_key]}
        type="select"
        label="Seção que define a pessoa atribuída"
        options={@assignments}
        prompt="Selecione uma atribuição"
        required
      />
      <p :if={@form[:scope].value == "assigned_user" && @assignments == []}>
        Configure primeiro uma seção com responsável por registro.
      </p>
      <.input field={@form[:read]} type="checkbox" label="Pode ler a seção" />
      <.input
        field={@form[:edit_stages]}
        type="select"
        multiple
        label="Etapas que permitem edição"
        options={@stages}
      />
    </fieldset>
    """
  end

  attr :form, :any, required: true
  attr :choices, :map, required: true
  attr :actors, :list, required: true
  attr :relationships, :list, required: true
  attr :assignments, :list, required: true

  def transition_permissions(assigns) do
    retained =
      for actor <- assigns.actors, actor["scope"] in ~w(participant assigned_user) do
        role = label_for(assigns.choices.roles, actor["role"])

        case actor["scope"] do
          "participant" ->
            "#{role} · Vínculo verificado: #{label_for(assigns.relationships, actor["relationship"])}"

          "assigned_user" ->
            "#{role} · Pessoa atribuída: #{label_for(assigns.assignments, actor["assignment_key"])}"
        end
      end

    assigns = assign(assigns, :retained, retained)

    ~H"""
    <fieldset id="transition-permissions">
      <legend>Quem pode executar a transição</legend>
      <.selector
        field={@form[:requester_roles]}
        multiple
        label="Papéis do próprio solicitante"
        choices={@choices}
        source={:roles}
      />
      <.selector
        field={@form[:department_roles]}
        multiple
        label="Papéis no departamento atribuído"
        choices={@choices}
        source={:roles}
      />
      <.selector
        field={@form[:fixed_department_actors]}
        multiple
        label="Papéis autorizados em um departamento fixo"
        choices={@choices}
        source={:fixed}
      />
      <div :if={@retained != []} id="transition-retained-actors">
        <p>Outras permissões mantidas nesta transição</p>
        <ul>
          <li :for={label <- @retained}>{label}</li>
        </ul>
      </div>
    </fieldset>
    """
  end

  defp label_for(options, key) do
    Enum.find_value(options, key, fn {label, value} -> if value == key, do: label end)
  end
end
