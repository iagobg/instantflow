defmodule InstantflowWeb.HandoffPanel do
  @moduledoc "Editor and synthetic, two-sided preview for a correction handoff."
  use InstantflowWeb, :html
  alias Instantflow.WorkflowCatalog.{CorrectionHandoffs, HandoffAuthoring}
  alias Instantflow.WorkflowRuntime.ParticipantPreview

  def form_params(settings) do
    access =
      Map.new(settings["visible_sections"], fn key ->
        {key, if(key in settings["editable_sections"], do: "edit", else: "read")}
      end)

    settings |> Map.drop(~w(visible_sections editable_sections)) |> Map.put("access", access)
  end

  def candidate(definition, params, selected) do
    raw = params["access"] || %{}

    access =
      if is_map(raw), do: Map.reject(raw, fn {key, _} -> String.starts_with?(key, "_unused_") end)

    sections = MapSet.new(definition["sections"], & &1["key"])

    if is_map(access) &&
         Enum.all?(access, fn {key, mode} -> key in sections && mode in ~w(private read edit) end) do
      settings =
        params
        |> Map.take(~w(review correction staff_role department family_role relationship))
        |> Map.put("visible_sections", for({key, mode} <- access, mode != "private", do: key))
        |> Map.put("editable_sections", for({key, "edit"} <- access, do: key))

      with {:ok, updated} <- HandoffAuthoring.change(definition, settings, selected) do
        edge =
          if selected do
            Enum.find(updated["transitions"], &(&1["key"] == selected))
          else
            existing = MapSet.new(definition["transitions"], & &1["key"])

            Enum.find(
              updated["transitions"],
              &(&1["handoff"] && !MapSet.member?(existing, &1["key"]))
            )
          end

        {:ok, updated, edge}
      end
    else
      {:error, "Escolha uma permissão para cada seção."}
    end
  end

  def preview(definition, edge) do
    settings = HandoffAuthoring.settings(definition, edge["key"])
    handoff = edge["handoff"]

    family =
      ParticipantPreview.project(definition, %{
        "page" => handoff["page"],
        "role" => settings["family_role"],
        "stage" => edge["to"],
        "verified" => "true"
      })

    fields = Instantflow.WorkflowCatalog.Definition.fields(definition)

    %{
      family: family,
      reviewer_fields: ParticipantPreview.reviewer_fields(definition, edge),
      documents: Enum.map(family.documents, &fields[&1]["label"]),
      editable_sections: settings["editable_sections"],
      review: label(definition["stages"], edge["from"]),
      correction: label(definition["stages"], edge["to"]),
      staff: label(definition["role_requirements"], settings["staff_role"]),
      department: label(definition["bindings"], settings["department"]),
      request_action: edge["label"]
    }
  end

  defp label(items, key), do: (Enum.find(items, &(&1["key"] == key)) || %{})["label"]

  attr :form, :any, required: true
  attr :definition, :map, required: true
  attr :mapped_departments, :map, required: true
  attr :department_names, :map, required: true
  attr :selected, :any, required: true
  attr :preview, :any, required: true
  attr :error, :any, required: true
  attr :published, :boolean, required: true
  attr :pending, :boolean, required: true
  attr :custom, :boolean, required: true

  def panel(assigns) do
    d = assigns.definition

    staff_roles = [
      assigns.form[:staff_role].value
      | d["creation"]["roles"] ++ (get_in(d, ["interface", "access", "view"]) || [])
    ]

    departments =
      for binding <- d["bindings"], binding["type"] == "department" do
        name = assigns.department_names[assigns.mapped_departments[binding["key"]]]
        {if(name, do: "#{name} · #{binding["label"]}", else: binding["label"]), binding["key"]}
      end

    assigns =
      assign(assigns,
        local_department:
          assigns.department_names[assigns.mapped_departments[assigns.form[:department].value]],
        stages: options(Enum.reject(d["stages"], & &1["terminal"])),
        correction_stages:
          options(
            Enum.filter(d["stages"], fn stage ->
              stage["key"] != assigns.form[:review].value &&
                (stage["key"] == assigns.form[:correction].value ||
                   CorrectionHandoffs.dedicated_stage?(d, stage["key"]))
            end)
          ),
        roles: options(d["role_requirements"]),
        family_roles: options(Enum.reject(d["role_requirements"], &(&1["key"] in staff_roles))),
        departments: departments,
        edges: Enum.filter(d["transitions"], & &1["handoff"])
      )

    ~H"""
    <section
      class="card template-section"
      data-editor-panel="authoring-handoffs"
      tabindex="-1"
      id="authoring-handoffs"
      aria-labelledby="handoff-title"
    >
      <h2 id="handoff-title">Devolução para correção</h2>
      <p>
        Escolha quem pede a correção, o que a família pode alterar e para qual etapa o registro volta.
      </p>
      <div :if={@edges != []} class="process-page-tabs" aria-label="Devoluções configuradas">
        <button
          :for={edge <- @edges}
          id={"edit-handoff-#{edge["key"]}"}
          type="button"
          class="btn"
          aria-pressed={to_string(@selected == edge["key"])}
          phx-click="choose-handoff"
          phx-value-key={edge["key"]}
          data-confirm={if @pending, do: "Descartar as alterações desta devolução?"}
        >{label(@definition["stages"], edge["from"])} → {label(@definition["stages"], edge["to"])}</button>
        <button
          :if={!@published}
          id="new-handoff"
          type="button"
          class="btn"
          phx-click="choose-handoff"
          phx-value-key=""
          data-confirm={if @pending, do: "Descartar as alterações desta devolução?"}
        >Nova devolução</button>
      </div>

      <.form
        :if={!@custom && (!@published || @selected)}
        for={@form}
        id="handoff-form"
        phx-change="dirty"
        phx-submit="save-handoff"
      >
        <fieldset disabled={@published || @selected != nil}>
          <legend>Etapas e responsáveis</legend>
          <div class="template-grid">
            <.input
              field={@form[:review]}
              type="select"
              label="Etapa de revisão e destino do reenvio"
              options={@stages}
            />
            <.input
              field={@form[:correction]}
              type="select"
              label="Etapa em que a família corrige"
              options={@correction_stages}
              prompt="Criar etapa de correção"
            />
            <.input
              field={@form[:staff_role]}
              type="select"
              label="Papel de quem solicita a correção"
              options={@roles}
            />
            <.input
              field={@form[:department]}
              type="select"
              label="Departamento que revisa o registro"
              options={@departments}
            />
            <.input
              field={@form[:family_role]}
              type="select"
              label="Papel da família"
              options={@family_roles}
              prompt="Criar papel de responsável familiar"
            />
            <.input
              field={@form[:relationship]}
              label="Chave do vínculo familiar verificado"
              required
              pattern="[a-z][a-z0-9_]{0,63}"
              maxlength="64"
            />
          </div>
        </fieldset>
        <fieldset disabled={@published}>
          <legend>O que a família vê</legend>
          <p>
            O acesso vale para todos os campos da seção. A edição fica disponível durante a correção.
          </p>
          <div class="handoff-sections">
            <div :for={section <- @definition["sections"]}>
              <.input
                id={"handoff-access-#{section["key"]}"}
                name={"handoff[access][#{section["key"]}]"}
                value={(@form[:access].value || %{})[section["key"]] || "private"}
                type="select"
                label={section["label"]}
                options={[
                  {"Não compartilhar", "private"},
                  {"Somente leitura", "read"},
                  {"Leitura e correção", "edit"}
                ]}
              />
              <small>{Enum.map_join(section["fields"], ", ", & &1["label"])}</small>
            </div>
          </div>
        </fieldset>

        <div :if={@preview} id="handoff-preview" aria-labelledby="handoff-preview-title">
          <h3 id="handoff-preview-title">Prévia da devolução</h3>
          <div class="template-grid">
            <article id="handoff-preview-staff" class="handoff-example">
              <h4>Equipe de revisão</h4>
              <p>{@preview.staff} · {@local_department || @preview.department} · {@preview.review}</p>
              <ul>
                <li :for={field <- @preview.reviewer_fields}>{field}</li>
              </ul>
              <strong>{@preview.request_action}</strong>
              <dl>
                <dt>Orientação para a família</dt><dd>
                  Confira o dado indicado e envie o registro para nova revisão.
                </dd>
                <dt>Motivo interno</dt><dd>Exemplo de anotação exclusiva da equipe.</dd>
              </dl>
            </article>
            <article id="handoff-preview-family" class="handoff-example">
              <h4>Família com vínculo verificado</h4>
              <%= if @preview.family.allowed? do %>
                <p>{@preview.correction}</p>
                <strong>O que corrigir</strong>
                <p>Confira o dado indicado e envie o registro para nova revisão.</p>
                <ul>
                  <li :for={field <- @preview.family.fields}>
                    {field.label} · {if hd(String.split(field.id, ".")) in @preview.editable_sections,
                      do: "Pode corrigir",
                      else: "Somente leitura"}
                  </li>
                  <li :for={label <- @preview.documents}>Documento · {label}</li>
                </ul>
                <p :for={action <- @preview.family.actions}>{action} → {@preview.review}</p>
              <% else %>
                <p>Este perfil não tem acesso ao registro.</p>
              <% end %>
            </article>
          </div>
        </div>
        <p :if={@selected && !@published && @preview}>
          Antes de publicar, confira o papel da família e o departamento em <.link href="#authoring-people">Pessoas e permissões</.link>.
        </p>
        <p :if={@error} id="handoff-error" role="status">{@error}</p>
        <button :if={!@published} class="btn primary" id="save-handoff">Salvar devolução no rascunho</button>
      </.form>
      <p :if={@custom} id="handoff-custom">
        Esta devolução usa regras personalizadas. Consulte as permissões em
        <.link href="#authoring-items">Formulário e regras</.link>
        e a página da família em <.link href="#workspace-configuration">Páginas e visualizações</.link>.
      </p>
      <p :if={@published && @edges == []}>
        Esta versão não possui devolução configurada neste editor.
      </p>
    </section>
    """
  end

  defp options(items), do: Enum.map(items, &{&1["label"], &1["key"]})
end
