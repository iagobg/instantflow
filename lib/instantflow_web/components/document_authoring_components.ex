defmodule InstantflowWeb.DocumentAuthoringComponents do
  @moduledoc "Form controls for private attachment review."
  use InstantflowWeb, :html

  attr :form, :any, required: true
  attr :assignment_options, :list, required: true
  attr :role_options, :list, required: true
  attr :department_bindings, :list, required: true

  def review(assigns) do
    ~H"""
    <fieldset
      id="document-review-settings"
      hidden={@form[:type].value != "attachment"}
    >
      <legend>Revisão do documento</legend>
      <.input
        field={@form[:document_reviewer_scope]}
        type="select"
        label="Quem pode revisar o documento"
        options={
          [
            {"Papéis em um departamento", "workflow_department"},
            {"Pessoa atribuída a uma seção", "assigned_user"}
          ] ++
            if(@form[:document_reviewer_scope].value == "custom",
              do: [{"Manter revisores existentes", "custom"}],
              else: []
            )
        }
      />
      <div :if={@form[:document_reviewer_scope].value == "assigned_user"}>
        <.input
          field={@form[:document_assignment_key]}
          type="select"
          label="Atribuição responsável pela revisão"
          options={@assignment_options}
          prompt="Escolha a seção com atribuição"
          required={@form[:type].value == "attachment"}
        />
        <p :if={@assignment_options == []}>
          Configure a atribuição de uma pessoa na seção antes de selecionar o revisor.
        </p>
      </div>
      <div :if={@form[:document_reviewer_scope].value == "workflow_department"}>
        <.input
          field={@form[:document_reviewers]}
          type="select"
          multiple
          label="Papéis revisores"
          options={@role_options}
        />
        <.input
          field={@form[:document_department]}
          type="select"
          label="Departamento revisor"
          options={@department_bindings}
          prompt="Selecione o departamento"
        />
      </div>
      <.input
        field={@form[:document_max_bytes]}
        type="number"
        label="Limite do documento em bytes"
        min="1"
        max="5242880"
      />
      <.input
        field={@form[:document_media_types]}
        type="select"
        multiple
        label="Formatos do documento"
        options={[
          {"PDF", "application/pdf"},
          {"PNG", "image/png"},
          {"JPEG", "image/jpeg"}
        ]}
      />
    </fieldset>
    """
  end
end
