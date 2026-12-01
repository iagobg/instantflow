defmodule InstantflowWeb.TemplateLive do
  use InstantflowWeb, :live_view
  import InstantflowWeb.WorkflowGraphComponents
  import InstantflowWeb.AuthoringPanels, only: [workspace_panel: 1, participant_preview_panel: 1]
  alias Instantflow.{Access, Identity, WorkflowCatalog, WorkflowCatalog.Templates}

  alias Instantflow.WorkflowCatalog.{
    ActorSelectors,
    AssignmentAuthoring,
    Authoring,
    Definition,
    Diff,
    Graph,
    HandoffAuthoring,
    Interchange,
    ViewAuthoring,
    Workspaces
  }

  alias InstantflowWeb.{
    ActorSelectorComponents,
    HandoffPanel,
    ProcessRoutes,
    PublicationDiagnostics,
    TemplatesLive
  }

  @editor_sections [
    {"authoring-overview", "Identificação"},
    {"authoring-items", "Formulário e regras"},
    {"authoring-stages", "Etapas e caminhos"},
    {"authoring-handoffs", "Devolução para correção"},
    {"authoring-people", "Pessoas e permissões"},
    {"workspace-configuration", "Páginas e visualizações"},
    {"advanced-template", "Definição avançada"},
    {"template-review", "Revisão e publicação"}
  ]

  @labels %{
    "stages" => "Etapa",
    "transitions" => "Transição",
    "sections" => "Seção",
    "fields" => "Campo",
    "access" => "Permissão de seção",
    "actions" => "Ação simulada",
    "roles" => "Papel simbólico",
    "bindings" => "Vínculo de departamento ou orçamento",
    "views" => "Visualização",
    "participants" => "Relacionamento verificado",
    "communications" => "Comunicação selecionada"
  }
  @field_labels %{
    "short_text" => "Texto curto",
    "long_text" => "Texto longo",
    "integer" => "Inteiro",
    "money" => "Dinheiro (centavos)",
    "date" => "Data",
    "datetime" => "Instante ISO 8601",
    "boolean" => "Sim/não",
    "single_choice" => "Escolha única",
    "multiple_choice" => "Múltipla escolha",
    "directory_reference" => "Referência de participante ou sujeito",
    "attachment" => "Documento privado"
  }

  def mount(_, _, socket) do
    if Identity.admin?(socket.assigns.current_scope) do
      scope = socket.assigns.current_scope

      if connected?(socket) do
        Phoenix.PubSub.subscribe(Instantflow.PubSub, Identity.department_topic(scope))
        Phoenix.PubSub.subscribe(Instantflow.PubSub, Access.roles_topic(scope))
      end

      {:ok,
       assign(socket,
         page_title: "Editor de modelo",
         draft: nil,
         creation_form: InstantflowWeb.CaseCreation.new_form(),
         diagnostic_focus: nil,
         editor_sections: @editor_sections,
         item_open?: false,
         item_filter: to_form(%{"collection" => ""}, as: :item_filter),
         unsaved: false,
         pending_forms: %{},
         conflict: nil,
         export: nil,
         graph_focus: "",
         selected_page_key: nil,
         selected_handoff: :first,
         preview: nil,
         preview_form: to_form(%{}, as: :preview),
         collection: "stages",
         parent: nil,
         original: nil,
         item_form: to_form(Authoring.form(), as: :item),
         picker: to_form(%{}, as: :picker),
         finance_account_form: to_form(%{}, as: :new_finance_account),
         local_roles: local_role_options(scope),
         budget_options: Instantflow.Finance.binding_options(socket.assigns.current_scope),
         department_options: Identity.department_options(socket.assigns.current_scope)
       )}
    else
      {:ok, denied(socket)}
    end
  end

  def handle_params(%{"id" => id}, _, socket) do
    case Templates.review(socket.assigns.current_scope, TemplatesLive.integer(id)) do
      {:ok, review} -> {:noreply, load(socket, review)}
      _ -> {:noreply, denied(socket)}
    end
  end

  def handle_event("focus-stage", %{"graph" => %{"stage" => stage}}, socket) do
    cond do
      not Identity.admin?(socket.assigns.current_scope) ->
        {:noreply, denied(socket)}

      stage == "" or Enum.any?(socket.assigns.draft.definition["stages"], &(&1["key"] == stage)) ->
        {:noreply,
         socket
         |> assign(graph_focus: stage)
         |> load_graph(socket.assigns.draft.definition)
         |> push_event("workflow-graph-focus", %{stage: stage})}

      true ->
        {:noreply, socket}
    end
  end

  def handle_event("focus-stage", _, socket), do: {:noreply, socket}

  def handle_event("pick", %{"picker" => p}, socket) do
    collection = p["collection"]
    parent = if collection == "actions", do: p["transition"], else: p["section"]

    if collection in Authoring.collections() and
         valid_parent?(socket.assigns.draft.definition, collection, parent),
       do: {:noreply, select_item(socket, collection, parent, nil)},
       else:
         {:noreply,
          put_flash(socket, :error, "Escolha uma seção ou transição válida para este item.")}
  end

  def handle_event(
        "move-view-column",
        %{"column" => ref, "direction" => direction},
        %{assigns: %{collection: "views", conflict: nil, draft: %{published_version_id: nil}}} =
          socket
      ) do
    form = socket.assigns.item_form

    case ViewAuthoring.move_column(selections(form[:columns].value), ref, direction) do
      {:ok, columns} ->
        params =
          Map.get_lazy(socket.assigns.pending_forms, "item", fn ->
            fields = [:key, :label, :type | Map.keys(ViewAuthoring.types())]
            Map.new(fields, &{Atom.to_string(&1), form[&1].value})
          end)
          |> Map.put("columns", columns)

        pending = Map.put(socket.assigns.pending_forms, "item", params)
        {:noreply, socket |> assign(pending_forms: pending) |> restore_pending_forms()}

      :error ->
        {:noreply, socket}
    end
  end

  def handle_event("move-view-column", _, socket), do: {:noreply, socket}

  def handle_event("new-calendar", _, %{assigns: %{draft: %{published_version_id: nil}}} = socket) do
    form =
      socket.assigns.view_fields.dates
      |> ViewAuthoring.new_calendar()
      |> Authoring.form()
      |> to_form(as: :item)

    {:noreply,
     socket
     |> select_item("views", nil, nil)
     |> assign(item_form: form)
     |> focus_control("item_key")}
  end

  def handle_event("new-calendar", _, socket), do: {:noreply, socket}

  def handle_event(
        "new-budget-binding",
        _,
        %{assigns: %{draft: %{published_version_id: nil}}} = socket
      ) do
    form = to_form(Authoring.form(%{"type" => "budget"}), as: :item)

    {:noreply,
     socket
     |> select_item("bindings", nil, nil)
     |> assign(item_form: form)
     |> focus_control("item_key")}
  end

  def handle_event("new-budget-binding", _, socket), do: {:noreply, socket}

  def handle_event(
        "new-private-section",
        _,
        %{assigns: %{draft: %{published_version_id: nil}}} = socket
      ) do
    form =
      Authoring.form()
      |> Ecto.Changeset.change(%{
        classification: "restricted",
        assignment_enabled: true,
        assignee_only: true
      })
      |> to_form(as: :item)

    {:noreply,
     socket
     |> select_item("sections", nil, nil)
     |> assign(item_form: form)
     |> focus_control("item_key")}
  end

  def handle_event("new-private-section", _, socket), do: {:noreply, socket}

  def handle_event("filter-items", %{"item_filter" => %{"collection" => collection}}, socket) do
    filter = if collection in Authoring.collections(), do: collection, else: ""

    {:noreply,
     socket
     |> assign(:item_filter, to_form(%{"collection" => filter}, as: :item_filter))
     |> list_items()}
  end

  def handle_event("browse-items", _, socket) do
    {:noreply,
     socket |> assign(:item_open?, false) |> list_items() |> focus_control("item-library-title")}
  end

  def handle_event("resume-item", _, socket) do
    {:noreply, socket |> assign(:item_open?, true) |> focus_control("selected-item")}
  end

  def handle_event("edit", %{"collection" => c, "parent" => p, "key" => key}, socket) do
    if c in Authoring.collections() and valid_parent?(socket.assigns.draft.definition, c, p),
      do: {:noreply, select_item(socket, c, p, key)},
      else: {:noreply, put_flash(socket, :error, TemplatesLive.message(:not_found))}
  end

  # LiveView restores phx-change forms on reconnect. The saved publication
  # remains authoritative if its acknowledgement was lost in this browser.
  def handle_event("dirty", _, %{assigns: %{draft: %{published_version_id: id}}} = socket)
      when is_integer(id),
      do: {:noreply, socket}

  def handle_event("dirty", params, socket) do
    pending =
      Map.merge(
        socket.assigns.pending_forms,
        Map.take(params, ~w(metadata mapping item interface_page workspace advanced handoff))
      )

    {:noreply, socket |> assign(pending_forms: pending) |> restore_pending_forms()}
  end

  def handle_event("discard-form", _, %{assigns: %{conflict: conflict}} = socket)
      when not is_nil(conflict) do
    {:noreply,
     put_flash(
       socket,
       :error,
       "Compare o conflito e preserve suas alterações antes de recarregar a versão salva."
     )}
  end

  def handle_event("discard-form", %{"form" => name}, socket) do
    {:noreply,
     socket |> assign(pending_forms: Map.delete(socket.assigns.pending_forms, name)) |> reload()}
  end

  def handle_event("choose-handoff", %{"key" => key}, socket) do
    d = socket.assigns.draft.definition

    if key == "" || Enum.any?(d["transitions"], &(&1["key"] == key && &1["handoff"])) do
      {:noreply,
       socket
       |> assign(
         selected_handoff: if(key != "", do: key),
         pending_forms: Map.delete(socket.assigns.pending_forms, "handoff")
       )
       |> load_handoff()
       |> restore_pending_forms()}
    else
      {:noreply, socket}
    end
  end

  def handle_event("save-handoff", _, %{assigns: %{draft: %{published_version_id: id}}} = socket)
      when not is_nil(id), do: {:noreply, socket}

  def handle_event("save-handoff", %{"handoff" => params}, socket) when is_map(params) do
    a = socket.assigns
    pending = Map.put(a.pending_forms, "handoff", params)
    socket = assign(socket, pending_forms: pending) |> restore_pending_forms()

    case HandoffPanel.candidate(
           a.draft.definition,
           socket.assigns.handoff_form.params,
           a.selected_handoff
         ) do
      {:ok, definition, edge} ->
        persist(
          assign(socket, :saving_form, "handoff"),
          definition,
          a.draft.bindings,
          {:handoff, edge["key"]}
        )

      {:error, _message} ->
        {:noreply, socket}
    end
  end

  def handle_event("preview-picker", %{"picker" => params}, socket) do
    {:noreply, assign(socket, picker: to_form(params, as: :picker))}
  end

  def handle_event("preview-participant", %{"preview" => params}, socket) do
    preview =
      Instantflow.WorkflowRuntime.ParticipantPreview.project(
        socket.assigns.draft.definition,
        params
      )

    {:noreply, assign(socket, preview: preview, preview_form: to_form(params, as: :preview))}
  end

  def handle_event("save-item", %{"item" => p}, socket) do
    socket =
      assign(socket,
        pending_forms: Map.put(socket.assigns.pending_forms, "item", p),
        saving_form: "item",
        unsaved: true
      )
      |> restore_pending_forms()

    a = socket.assigns

    socket =
      assign(socket,
        unsaved: true,
        item_form:
          to_form(Authoring.form() |> Ecto.Changeset.cast(p, Map.keys(Authoring.form().types)),
            as: :item
          )
      )

    case Authoring.change_item(a.draft.definition, a.collection, a.parent, a.original, p) do
      {:ok, definition, key} ->
        persist(socket, definition, a.draft.bindings, key)

      {:error, reason} ->
        {:noreply,
         put_flash(assign(socket, saving_form: nil), :error, TemplatesLive.message(reason))}
    end
  end

  def handle_event("remove", %{"collection" => c, "parent" => p, "key" => key}, socket) do
    case Authoring.remove(socket.assigns.draft.definition, c, p, key) do
      {:ok, definition} ->
        persist(socket, definition, prune_bindings(socket.assigns.draft.bindings, definition))

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, TemplatesLive.message(reason))}
    end
  end

  def handle_event("move-stage", %{"key" => key, "direction" => direction}, socket) do
    if socket.assigns.unsaved or socket.assigns.conflict != nil do
      {:noreply,
       put_flash(
         socket,
         :error,
         "Salve ou revise as alterações pendentes antes de reorganizar as etapas."
       )}
    else
      case Authoring.move_stage(socket.assigns.draft.definition, key, direction) do
        {:ok, definition} -> persist(socket, definition, socket.assigns.draft.bindings)
        {:error, reason} -> {:noreply, put_flash(socket, :error, TemplatesLive.message(reason))}
      end
    end
  end

  def handle_event("metadata", %{"metadata" => p}, socket) do
    socket =
      assign(socket,
        pending_forms: Map.put(socket.assigns.pending_forms, "metadata", p),
        saving_form: "metadata",
        unsaved: true
      )
      |> restore_pending_forms()

    d = socket.assigns.draft

    persist(
      socket,
      Map.merge(d.definition, Map.take(p, ~w(name description template_version))),
      d.bindings
    )
  end

  def handle_event("workspace-labels", %{"workspace" => params}, socket) do
    socket =
      assign(socket,
        pending_forms: Map.put(socket.assigns.pending_forms, "workspace", params),
        saving_form: "workspace",
        unsaved: true
      )
      |> restore_pending_forms()

    draft = socket.assigns.draft

    interface =
      Instantflow.WorkflowCatalog.Workspaces.configuration(draft.definition)
      |> Map.put("labels", Map.take(params, ~w(resource resources catalog actor destination)))

    persist(
      socket,
      Map.put(
        draft.definition,
        "interface",
        Map.merge(Map.get(draft.definition, "interface", %{}), interface)
      ),
      draft.bindings
    )
  end

  def handle_event(
        "pick-page",
        _,
        %{assigns: %{pending_forms: %{"interface_page" => _}}} = socket
      ) do
    {:noreply,
     put_flash(socket, :error, "Salve a página atual antes de trocar ou reorganizar páginas.")}
  end

  def handle_event("pick-page", %{"key" => key}, socket) do
    {:noreply, socket |> assign(:selected_page_key, key) |> load_review()}
  end

  def handle_event("create-finance-account", %{"new_finance_account" => params}, socket) do
    case Instantflow.Finance.create_account(
           socket.assigns.current_scope,
           TemplatesLive.integer(params["department_id"]),
           params["name"]
         ) do
      {:ok, _} ->
        {:noreply,
         assign(socket,
           budget_options: Instantflow.Finance.binding_options(socket.assigns.current_scope),
           finance_account_form: to_form(%{}, as: :new_finance_account)
         )}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, InstantflowWeb.RuntimeErrors.message(reason))}
    end
  end

  def handle_event("new-page", _, %{assigns: %{pending_forms: %{"interface_page" => _}}} = socket) do
    {:noreply,
     put_flash(socket, :error, "Salve a página atual antes de trocar ou reorganizar páginas.")}
  end

  def handle_event("new-page", _, socket) do
    params =
      interface_page(socket.assigns.draft.definition, nil)
      |> Map.merge(%{"key" => "", "label" => "", "blocks" => ["records"]})

    {:noreply,
     assign(socket,
       selected_page_key: "",
       interface_page_form: to_form(params, as: :interface_page)
     )}
  end

  def handle_event("save-interface-page", %{"interface_page" => params}, socket) do
    socket =
      assign(socket,
        pending_forms: Map.put(socket.assigns.pending_forms, "interface_page", params),
        saving_form: "interface_page",
        unsaved: true
      )
      |> restore_pending_forms()

    draft = socket.assigns.draft
    interface = Instantflow.WorkflowCatalog.Workspaces.configuration(draft.definition)

    page = %{
      "key" => params["key"],
      "label" => params["label"],
      "blocks" => List.wrap(params["blocks"]) |> Enum.reject(&(&1 == ""))
    }

    page =
      if params["participant_enabled"] == "true" do
        audience =
          for value <- List.wrap(params["participant_audience"]), value != "" do
            case Jason.decode(value) do
              {:ok, actor} when is_map(actor) -> actor
              _ -> %{}
            end
          end

        projection = %{
          "visibility_roles" => selections(params["participant_visibility"]),
          "audience" => audience,
          "fields" => selections(params["participant_fields"]),
          "documents" => selections(params["participant_documents"]),
          "actions" => selections(params["participant_actions"]),
          "status" => params["participant_status"] == "true",
          "history" => params["participant_history"] == "true"
        }

        projection =
          if selections(params["participant_messages"]) == [],
            do: projection,
            else: Map.put(projection, "messages", selections(params["participant_messages"]))

        Map.put(page, "participant", projection)
      else
        page
      end

    pages =
      if Enum.any?(interface["pages"], &(&1["key"] == page["key"])),
        do:
          Enum.map(interface["pages"], fn old ->
            if old["key"] == page["key"], do: page, else: old
          end),
        else: interface["pages"] ++ [page]

    interface = Map.put(interface, "pages", pages)

    access =
      Map.new(~w(view configure operate), fn key ->
        {key,
         List.wrap(params["access_" <> key] || draft.definition["creation"]["roles"])
         |> Enum.reject(&(&1 == ""))}
      end)

    interface = Map.put(interface, "access", access)

    interface =
      if params["close_transition"] in [nil, ""],
        do: Map.delete(interface, "lifecycle"),
        else: Map.put(interface, "lifecycle", %{"close_transition" => params["close_transition"]})

    interface =
      if "operations" in draft.definition["capabilities"] or
           Enum.any?(pages, fn p ->
             Enum.any?(
               p["blocks"],
               &(&1 in Instantflow.WorkflowCatalog.Interface.operational_blocks())
             )
           end) do
        contract =
          Instantflow.WorkflowCatalog.OperationalContract.resolve(draft.definition) ||
            Instantflow.WorkflowCatalog.OperationalContract.defaults()

        methods =
          if Map.has_key?(params, "payment_methods"),
            do: selections(params["payment_methods"]),
            else: contract["payment_methods"]

        Map.put(interface, "operations", Map.put(contract, "payment_methods", methods))
      else
        interface
      end

    required =
      Enum.flat_map(pages, fn p ->
        Enum.map(p["blocks"], &Instantflow.WorkflowCatalog.Interface.required_capability/1)
      end)

    capabilities =
      Enum.filter(
        Instantflow.WorkflowCatalog.Capabilities.supported(),
        &(&1 in draft.definition["capabilities"] or &1 in required)
      )

    interface =
      if params["finance_binding"] in [nil, ""],
        do: Map.delete(interface, "finance"),
        else:
          Map.put(interface, "finance", %{
            "account_binding" => params["finance_binding"],
            "scope" => params["finance_scope"] || "process",
            "view_roles" => selections(params["finance_roles"])
          })

    definition =
      draft.definition |> Map.put("interface", interface) |> Map.put("capabilities", capabilities)

    persist(assign(socket, :selected_page_key, page["key"]), definition, draft.bindings)
  end

  def handle_event(
        "move-interface-block",
        _,
        %{assigns: %{pending_forms: %{"interface_page" => _}}} = socket
      ) do
    {:noreply,
     put_flash(socket, :error, "Salve a página atual antes de trocar ou reorganizar páginas.")}
  end

  def handle_event("move-interface-block", %{"index" => raw, "direction" => direction}, socket) do
    draft = socket.assigns.draft
    config = Instantflow.WorkflowCatalog.Workspaces.configuration(draft.definition)
    page_key = socket.assigns.selected_page_key || hd(config["pages"])["key"]

    with {index, ""} <- Integer.parse(raw), true <- direction in ["up", "down"] do
      pages =
        Enum.map(config["pages"], fn page ->
          if page["key"] == page_key do
            target = index + if(direction == "up", do: -1, else: 1)

            if index >= 0 and target >= 0 and index < length(page["blocks"]) and
                 target < length(page["blocks"]) do
              blocks = page["blocks"]

              Map.put(
                page,
                "blocks",
                blocks
                |> List.replace_at(index, Enum.at(blocks, target))
                |> List.replace_at(target, Enum.at(blocks, index))
              )
            else
              page
            end
          else
            page
          end
        end)

      persist(
        socket,
        Map.put(draft.definition, "interface", Map.put(config, "pages", pages)),
        draft.bindings
      )
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("bindings", %{"mapping" => p}, socket) do
    socket =
      assign(socket,
        pending_forms: Map.put(socket.assigns.pending_forms, "mapping", p),
        saving_form: "mapping",
        unsaved: true
      )
      |> restore_pending_forms()

    roles =
      Map.new(p["roles"] || %{}, fn {key, values} ->
        {key, List.wrap(values) |> Enum.reject(&(&1 == ""))}
      end)
      |> Map.reject(fn {_, values} -> values == [] end)

    departments =
      (p["departments"] || %{})
      |> Map.reject(fn {_, id} -> id == "" end)
      |> Map.new(fn {key, id} -> {key, TemplatesLive.integer(id)} end)

    d =
      put_in(
        socket.assigns.draft.definition,
        ["assignment", "department_binding"],
        p["assignment"]
      )

    budgets =
      Map.new(p["budgets"] || %{}, fn {k, id} -> {k, TemplatesLive.integer(id)} end)
      |> Map.reject(fn {_, id} -> is_nil(id) end)

    bindings = %{"roles" => roles, "departments" => departments}
    bindings = if budgets == %{}, do: bindings, else: Map.put(bindings, "budgets", budgets)
    persist(socket, d, bindings)
  end

  def handle_event("advanced", %{"advanced" => p}, socket) do
    socket =
      assign(socket,
        pending_forms: Map.put(socket.assigns.pending_forms, "advanced", p),
        saving_form: "advanced",
        unsaved: true
      )
      |> restore_pending_forms()

    case Interchange.decode(p["json"]) do
      {:ok, definition} ->
        persist(socket, definition, socket.assigns.draft.bindings)

      _ ->
        {:noreply,
         put_flash(assign(socket, saving_form: nil), :error, TemplatesLive.message(:invalid_json))}
    end
  end

  def handle_event("publication-error", %{"index" => index}, socket)
      when is_binary(index) and byte_size(index) <= 6 do
    with {i, ""} when i >= 0 <- Integer.parse(index),
         %{} = error <- Enum.at(socket.assigns.review_errors, i) do
      {:noreply, focus_diagnostic(socket, error)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("publication-error", _, socket), do: {:noreply, socket}

  def handle_event(event, params, socket)
      when event in ["start-published-record", "recover-creation"] do
    a = socket.assigns
    source = {:publication, a.draft.workflow_id, a.draft.published_version_id}

    path = fn id ->
      ~p"/o/#{a.current_scope.organization.slug}/processos/#{a.draft.workflow_id}/registros/#{id}"
    end

    action =
      if event == "start-published-record" and a.first_record != :record,
        do: :unavailable,
        else: event

    case InstantflowWeb.CaseCreation.handle(action, params, socket, source, path) do
      {:error, _, updated} ->
        {:noreply,
         updated
         |> reload()
         |> put_flash(
           :error,
           "Não é possível iniciar um registro desta publicação com seu acesso atual."
         )}

      result ->
        result
    end
  end

  def handle_event("reload", _, socket) do
    {:noreply,
     socket |> assign(pending_forms: %{}) |> reload() |> assign(conflict: nil, unsaved: false)}
  end

  def handle_event("review-publication", _, socket) do
    {:noreply, assign(socket, publication_confirmation: true)}
  end

  def handle_event("cancel-publication", _, socket) do
    {:noreply, assign(socket, publication_confirmation: false)}
  end

  def handle_event("publish", _, %{assigns: %{publication_confirmation: false}} = socket),
    do: {:noreply, socket}

  def handle_event("publish", _, %{assigns: %{unsaved: true}} = socket),
    do: {:noreply, put_flash(socket, :error, "Salve os formulários pendentes antes de publicar.")}

  def handle_event("publish", _, %{assigns: %{conflict: conflict}} = socket)
      when not is_nil(conflict),
      do: {:noreply, put_flash(socket, :error, "Resolva o conflito antes de publicar.")}

  def handle_event("publish", _, socket) do
    case Templates.publish(
           socket.assigns.current_scope,
           socket.assigns.draft.id,
           socket.assigns.draft.revision
         ) do
      {:ok, version} ->
        {:noreply,
         reload(socket)
         |> clear_flash(:error)
         |> put_flash(
           :info,
           "Versão #{version.number} publicada. Solicitações existentes preservam sua versão."
         )}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, TemplatesLive.message(reason))}
    end
  end

  def handle_event("export", _, socket) do
    case Templates.export(socket.assigns.current_scope, :draft, socket.assigns.draft.id) do
      {:ok, exported} -> {:noreply, assign(socket, export: exported)}
      {:error, reason} -> {:noreply, put_flash(socket, :error, TemplatesLive.message(reason))}
    end
  end

  defp persist(socket, definition, bindings, saved_selection \\ nil) do
    saved_form = socket.assigns[:saving_form]
    socket = assign(socket, saving_form: nil)

    case Templates.save(
           socket.assigns.current_scope,
           socket.assigns.draft.id,
           socket.assigns.draft.revision,
           definition,
           bindings
         ) do
      {:ok, _} ->
        socket =
          case saved_selection do
            {:handoff, key} -> assign(socket, selected_handoff: key)
            nil -> socket
            key -> assign(socket, original: key)
          end

        socket =
          assign(socket,
            pending_forms: Map.delete(socket.assigns.pending_forms, saved_form),
            saving_form: nil
          )

        {:noreply,
         reload(socket)
         |> clear_flash(:error)
         |> put_flash(:info, "Rascunho salvo. Revise antes de publicar.")}

      {:error, :conflict} ->
        case Templates.get(socket.assigns.current_scope, socket.assigns.draft.id) do
          {:ok, current} ->
            {:noreply,
             socket
             |> assign(
               conflict: %{json: Interchange.encode(definition), revision: current.revision},
               unsaved: true
             )
             |> stream(
               :conflicts,
               Enum.with_index(
                 Diff.compare(
                   %{"definition" => current.definition, "bindings" => current.bindings},
                   %{"definition" => definition, "bindings" => bindings}
                 )
               )
               |> Enum.map(fn {change, i} -> Map.put(change, :id, i) end),
               reset: true
             )
             |> put_flash(:error, TemplatesLive.message(:conflict))}

          _ ->
            {:noreply, denied(socket)}
        end

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, TemplatesLive.message(reason))}
    end
  end

  defp reload(socket) do
    case Templates.review(socket.assigns.current_scope, socket.assigns.draft.id) do
      {:ok, review} -> load(socket, review)
      _ -> denied(socket)
    end
  end

  defp load(socket, review) do
    d = review.draft.definition
    fields = Definition.fields(d)
    errors = Enum.map(review.errors, &PublicationDiagnostics.for_error(&1, d))

    socket
    |> publication_controls(review.draft)
    |> publication_audience(review.draft)
    |> assign(
      draft: review.draft,
      published_number: review.published_number,
      preview: nil,
      review_errors: errors,
      section_errors: Enum.frequencies_by(errors, & &1.panel),
      change_count: length(review.changes),
      publication_confirmation: false,
      review_warnings: review.warnings,
      unsaved: false,
      conflict: nil,
      export: nil,
      interface_pages: Instantflow.WorkflowCatalog.Workspaces.pages(d),
      interface_page_form:
        to_form(interface_page(d, socket.assigns.selected_page_key), as: :interface_page),
      interface_blocks: Instantflow.WorkflowCatalog.Workspaces.blocks(),
      participant_audience_options: participant_audience_options(d),
      communication_options:
        Enum.map(Map.get(d, "communications", []), &{&1["label"], &1["key"]}),
      assignment_options: AssignmentAuthoring.section_options(d),
      relationship_options: Enum.map(Map.get(d, "participants", []), &{&1["label"], &1["key"]}),
      budget_binding_options:
        for(
          binding <- d["bindings"],
          binding["type"] == "budget",
          do: {binding["label"], binding["key"]}
        ),
      actor_options: ActorSelectors.options(d),
      amount_options:
        for(
          {ref, %{"type" => "money", "currency" => "BRL"} = field} <- fields,
          do: {field["label"] <> " · " <> ref, ref}
        )
        |> Enum.sort(),
      quantity_options:
        for(
          {ref, %{"type" => "integer"} = field} <- fields,
          do: {field["label"] <> " · " <> ref, ref}
        )
        |> Enum.sort(),
      close_options: Enum.map(d["transitions"], &{&1["label"], &1["key"]}),
      workspace_form: to_form(Instantflow.WorkflowCatalog.Workspaces.labels(d), as: :workspace),
      metadata_form: to_form(Map.take(d, ~w(name description template_version)), as: :metadata),
      mapping_form: to_form(%{}, as: :mapping),
      advanced_form: to_form(%{"json" => Interchange.encode(d)}, as: :advanced),
      stage_options: Enum.map(d["stages"], &{&1["label"], &1["key"]}),
      view_fields: ViewAuthoring.field_options(fields),
      field_options:
        Enum.map(fields, fn {key, field} ->
          {field["label"] <> " · " <> key, key}
        end)
        |> Enum.sort(),
      section_options: Enum.map(d["sections"], &{&1["label"], &1["key"]}),
      transition_options: Enum.map(d["transitions"], &{&1["label"], &1["key"]}),
      collection_options: Enum.map(@labels, fn {k, v} -> {v, k} end) |> Enum.sort(),
      field_types: Enum.map(Authoring.field_types(), &{@field_labels[&1], &1})
    )
    |> load_handoff()
    |> list_items()
    |> load_graph(d)
    |> stream(
      :changes,
      Enum.with_index(review.changes) |> Enum.map(fn {c, i} -> Map.put(c, :id, i) end),
      reset: true
    )
    |> stream(:roles, review.roles, reset: true)
    |> restore_selection()
    |> restore_pending_forms()
  end

  defp load_handoff(socket) do
    d = socket.assigns.draft.definition

    key =
      case socket.assigns.selected_handoff do
        :first ->
          edge = Enum.find(d["transitions"], & &1["handoff"])
          edge && edge["key"]

        key ->
          key
      end

    settings = if key, do: HandoffAuthoring.settings(d, key)
    selected = if Enum.any?(d["transitions"], &(&1["key"] == key && &1["handoff"])), do: key
    params = HandoffPanel.form_params(settings || HandoffAuthoring.defaults(d))

    socket
    |> assign(
      selected_handoff: selected,
      handoff_defaults: params,
      handoff_custom: selected != nil && is_nil(settings)
    )
    |> show_handoff(params)
  end

  defp show_handoff(socket, params) do
    a = socket.assigns
    # Disabled controls are omitted from browser submissions while editing a saved loop.
    params =
      if a.selected_handoff do
        Map.put(a.handoff_defaults, "access", params["access"] || %{})
      else
        params
      end

    form = to_form(params, as: :handoff)

    case HandoffPanel.candidate(a.draft.definition, params, a.selected_handoff) do
      {:ok, definition, edge} ->
        assign(socket,
          handoff_form: form,
          handoff_preview: HandoffPanel.preview(definition, edge),
          handoff_error: nil
        )

      {:error, message} ->
        assign(socket, handoff_form: form, handoff_preview: nil, handoff_error: message)
    end
  end

  defp load_graph(socket, definition) do
    focus =
      if Enum.any?(definition["stages"], &(&1["key"] == socket.assigns.graph_focus)),
        do: socket.assigns.graph_focus,
        else: ""

    graph = Graph.layout(definition, focus)
    {inspected_stage, connections} = inspection(definition, focus)

    socket
    |> assign(
      graph_width: graph.width,
      inspected_stage: inspected_stage,
      graph_height: graph.height,
      graph_focus: focus,
      graph_form: to_form(%{"stage" => focus}, as: :graph)
    )
    |> stream(:graph_nodes, graph.nodes, reset: true)
    |> stream(:graph_steps, graph.nodes, reset: true)
    |> stream(:graph_edges, graph.edges, reset: true)
    |> stream(:inspection_edges, connections, reset: true)
  end

  defp restore_selection(socket) do
    a = socket.assigns

    if valid_parent?(a.draft.definition, a.collection, a.parent) do
      key =
        if Enum.any?(
             Authoring.items(a.draft.definition, a.collection, a.parent),
             &(Authoring.identity(&1, a.collection) == a.original)
           ),
           do: a.original

      select(socket, a.collection, a.parent, key)
    else
      select(socket, "stages", nil, nil)
    end
  end

  defp list_items(socket) do
    filter = socket.assigns.item_filter[:collection].value
    collections = if filter == "", do: Authoring.collections(), else: [filter]
    items = rows(socket.assigns.draft.definition, collections)
    socket |> assign(:items_empty?, items == []) |> stream(:items, items, reset: true)
  end

  defp rows(d, collections) do
    for c <- collections, {p, items} <- groups(d, c), item <- items do
      key = Authoring.identity(item, c)

      %{
        id: c <> "-" <> (p || "root") <> "-" <> String.replace(key, ":", "-"),
        collection: c,
        parent: p || "",
        key: key,
        kind: @labels[c],
        first?: item == List.first(items),
        last?: item == List.last(items),
        label: item_label(d, c, item, key),
        detail: item_detail(c, item, p || key)
      }
    end
  end

  defp item_detail("transitions", %{"finance" => %{} = finance} = edge, _) do
    label = InstantflowWeb.BudgetAuthoringComponents.operation_label(finance["operation"])
    "#{edge["from"]} → #{edge["to"]} · #{label} · #{finance["account_binding"]}"
  end

  defp item_detail("transitions", edge, _), do: "#{edge["from"]} → #{edge["to"]}"
  defp item_detail(_, _, key), do: key

  defp item_label(d, "access", item, _) do
    role = Enum.find(d["role_requirements"], &(&1["key"] == item["role"]))
    if(role, do: role["label"], else: item["role"]) <> " · " <> scope_label(item["scope"])
  end

  defp item_label(_, "actions", item, _),
    do: action_label(item["type"]) <> " · " <> behavior_label(item["behavior"])

  defp item_label(_, _, item, key), do: item["label"] || key

  defp groups(d, c) when c in ~w(fields access), do: Enum.map(d["sections"], &{&1["key"], &1[c]})
  defp groups(d, "actions"), do: Enum.map(d["transitions"], &{&1["key"], &1["actions"]})
  defp groups(d, c), do: [{nil, Authoring.items(d, c, nil)}]

  defp select_item(socket, collection, parent, key) do
    socket
    |> assign(pending_forms: Map.delete(socket.assigns.pending_forms, "item"))
    |> select(collection, parent, key)
    |> assign(:item_open?, true)
    |> focus_control("selected-item")
    |> restore_pending_forms()
  end

  defp restore_pending_forms(socket) do
    forms = %{
      "metadata" => :metadata_form,
      "mapping" => :mapping_form,
      "item" => :item_form,
      "interface_page" => :interface_page_form,
      "workspace" => :workspace_form,
      "advanced" => :advanced_form
    }

    Enum.reduce(socket.assigns.pending_forms, socket, fn
      {"handoff", params}, state ->
        show_handoff(state, params)

      {name, params}, state ->
        form =
          if name == "item" do
            to_form(
              Ecto.Changeset.cast(Authoring.form(), params, Map.keys(Authoring.form().types)),
              as: :item
            )
          else
            to_form(params, as: name)
          end

        assign(state, Map.fetch!(forms, name), form)
    end)
    |> assign(unsaved: map_size(socket.assigns.pending_forms) > 0)
  end

  defp select(socket, c, p, key) do
    item =
      Enum.find(
        Authoring.items(socket.assigns.draft.definition, c, p),
        &(Authoring.identity(&1, c) == key)
      ) || %{}

    assign(socket,
      collection: c,
      collection_label: @labels[c],
      selected_item: item,
      custom_assignment_managers: AssignmentAuthoring.custom_managers?(item),
      parent: p,
      original: key,
      picker:
        to_form(
          %{
            "collection" => c,
            "section" => if(c in ~w(fields access), do: p),
            "transition" => if(c == "actions", do: p)
          },
          as: :picker
        ),
      item_form: to_form(Authoring.form(item, socket.assigns.draft.definition), as: :item),
      unsaved: false
    )
  end

  defp valid_parent?(d, c, p) when c in ~w(fields access),
    do: Enum.any?(d["sections"], &(&1["key"] == p))

  defp valid_parent?(d, "actions", p), do: Enum.any?(d["transitions"], &(&1["key"] == p))
  defp valid_parent?(_, _, _), do: true

  defp load_review(socket) do
    {:ok, review} = Templates.review(socket.assigns.current_scope, socket.assigns.draft.id)
    load(socket, review)
  end

  defp interface_page(definition, key) do
    page =
      Enum.find(Instantflow.WorkflowCatalog.Workspaces.pages(definition), &(&1["key"] == key)) ||
        hd(Instantflow.WorkflowCatalog.Workspaces.pages(definition))

    projection = page["participant"] || %{}

    page =
      Map.merge(page, %{
        "participant_enabled" => Map.has_key?(page, "participant"),
        "participant_visibility" => projection["visibility_roles"] || [],
        "participant_audience" => Enum.map(projection["audience"] || [], &Jason.encode!/1),
        "participant_fields" => projection["fields"] || [],
        "participant_documents" => projection["documents"] || [],
        "participant_actions" => projection["actions"] || [],
        "participant_messages" => projection["messages"] || [],
        "participant_status" => Map.get(projection, "status", true),
        "participant_history" => Map.get(projection, "history", false),
        "finance_binding" =>
          get_in(definition, ["interface", "finance", "account_binding"]) || "",
        "finance_scope" => get_in(definition, ["interface", "finance", "scope"]) || "process",
        "finance_roles" => get_in(definition, ["interface", "finance", "view_roles"]) || []
      })

    params =
      Enum.reduce(~w(view configure operate), page, fn action, values ->
        Map.put(
          values,
          "access_" <> action,
          get_in(definition, ["interface", "access", action]) || definition["creation"]["roles"]
        )
      end)

    params =
      Map.put(
        params,
        "payment_methods",
        (Instantflow.WorkflowCatalog.OperationalContract.resolve(definition) ||
           Instantflow.WorkflowCatalog.OperationalContract.defaults())["payment_methods"]
      )

    Map.put(
      params,
      "close_transition",
      Instantflow.WorkflowCatalog.Workspaces.close_transition(definition)
    )
  end

  def handle_info(:departments_changed, socket) do
    {:noreply,
     assign(
       socket,
       :department_options,
       Identity.department_options(socket.assigns.current_scope)
     )}
  end

  def handle_info(:roles_changed, socket) do
    {:noreply,
     socket
     |> assign(:local_roles, local_role_options(socket.assigns.current_scope))
     |> publication_audience(socket.assigns.draft)}
  end

  def handle_info(event, socket) when event in [:workspaces_changed, :permissions_changed] do
    case socket.assigns.draft do
      %{published_version_id: id} = draft when is_integer(id) ->
        {:noreply, publication_controls(socket, draft)}

      _ ->
        {:noreply, socket}
    end
  end

  defp publication_controls(socket, draft) do
    scope = socket.assigns.current_scope
    published_id = draft.published_version_id

    workspace? =
      not is_nil(published_id) and
        match?(%{id: ^published_id}, Workspaces.get(scope, draft.workflow_id))

    assign(socket,
      published_workspace?: workspace?,
      first_record: first_record(scope, draft, workspace?)
    )
  end

  defp first_record(_scope, _draft, false), do: nil

  defp first_record(scope, draft, true) do
    if WorkflowCatalog.creatable?(scope, draft.workflow_id) do
      if Workspaces.operational?(draft.definition) do
        page =
          Enum.find(
            Workspaces.pages(draft.definition),
            &("resources" in &1["blocks"] && !Map.has_key?(&1, "participant"))
          )

        if page && Workspaces.allowed?(scope, draft, "view") &&
             Workspaces.allowed?(scope, draft, "operate"),
           do:
             {:service,
              ProcessRoutes.page_path(scope, draft.workflow_id, page["key"], nil) <>
                "#open-visit-form"}
      else
        :record
      end
    end
  end

  defp local_role_options(scope) do
    accounts =
      Enum.map(
        Access.membership_roles(),
        &{ActorSelectorComponents.membership_role_label(&1), &1}
      )

    organization = Enum.map(Access.list_roles(scope), &{&1.name, &1.key})
    [{"Papéis da organização", organization}, {"Perfis de acesso", accounts}]
  end

  defp publication_audience(socket, draft) do
    labels =
      for {_group, options} <- socket.assigns.local_roles,
          {label, key} <- options,
          into: %{},
          do: {key, label}

    review_roles =
      for edge <- draft.definition["transitions"],
          actor <- edge["actors"],
          actor["scope"] != "requester",
          do: actor["role"]

    assign(socket,
      published_requesters: role_names(draft, draft.definition["creation"]["roles"], labels),
      published_reviewers: role_names(draft, review_roles, labels)
    )
  end

  defp role_names(draft, keys, labels) do
    for role <- draft.definition["role_requirements"], role["key"] in keys do
      profiles = get_in(draft.bindings, ["roles", role["key"]]) || []

      if profiles == [],
        do: role["label"],
        else:
          role["label"] <>
            " (" <> Enum.map_join(profiles, ", ", &Map.get(labels, &1, &1)) <> ")"
    end
  end

  defp focus_diagnostic(socket, %{selection: {:item, c, p, key}} = error) do
    a = socket.assigns

    if Map.has_key?(a.pending_forms, "item") &&
         {a.collection, a.parent || "", a.original} != {c, p || "", key} do
      put_flash(
        socket,
        :error,
        "Salve ou descarte a edição do item atual antes de corrigir outro."
      )
    else
      socket =
        if Map.has_key?(a.pending_forms, "item"), do: socket, else: select_item(socket, c, p, key)

      socket |> assign(:item_open?, true) |> focus_control(error.id)
    end
  end

  defp focus_diagnostic(socket, %{selection: {:page, key}} = error) do
    current = socket.assigns.interface_page_form[:key].value

    cond do
      current == key ->
        focus_control(socket, error.id)

      Map.has_key?(socket.assigns.pending_forms, "interface_page") ->
        put_flash(
          socket,
          :error,
          "Salve ou descarte a edição da página atual antes de corrigir outra."
        )

      true ->
        socket |> assign(:selected_page_key, key) |> load_review() |> focus_control(error.id)
    end
  end

  defp focus_diagnostic(socket, error), do: focus_control(socket, error.id)

  defp focus_control(socket, id) do
    assign(socket, :diagnostic_focus, %{id: id, sequence: System.unique_integer([:positive])})
  end

  defp focus_command(id) do
    JS.dispatch("editor:reveal", to: "#" <> id) |> JS.focus(to: "#" <> id)
  end

  defp issue_count(1), do: "1 pendência"
  defp issue_count(n), do: "#{n} pendências"

  defp form_anchor("handoff"), do: "#authoring-handoffs"
  defp form_anchor("metadata"), do: "#authoring-overview"
  defp form_anchor("mapping"), do: "#authoring-people"
  defp form_anchor("item"), do: "#authoring-items"
  defp form_anchor("interface_page"), do: "#workspace-configuration"
  defp form_anchor("workspace"), do: "#workspace-labels-form"
  defp form_anchor("advanced"), do: "#advanced-template"

  defp form_label("handoff"), do: "Devolução para correção"
  defp form_label("metadata"), do: "Identificação do processo"
  defp form_label("mapping"), do: "Pessoas e permissões"
  defp form_label("item"), do: "Item em edição"
  defp form_label("interface_page"), do: "Página em edição"
  defp form_label("workspace"), do: "Nomes dos recursos"
  defp form_label(_), do: "Definição avançada"

  defp selections(value), do: List.wrap(value) |> Enum.reject(&(&1 == ""))

  defp participant_audience_options(definition) do
    options =
      for role <- definition["role_requirements"],
          spec <-
            [%{"scope" => "requester"}, %{"scope" => "assigned_department"}] ++
              for(
                participant <- Map.get(definition, "participants", []),
                do: %{"scope" => "participant", "relationship" => participant["key"]}
              ) ++
              for(
                binding <- definition["bindings"],
                binding["type"] == "department",
                do: %{"scope" => "workflow_department", "department_binding" => binding["key"]}
              ) do
        actor = Map.put(spec, "role", role["key"])

        {role["label"] <>
           " · " <>
           spec["scope"] <> " " <> (spec["relationship"] || spec["department_binding"] || ""),
         Jason.encode!(actor)}
      end

    imported =
      for page <- Instantflow.WorkflowCatalog.ParticipantPages.pages(definition),
          actor <- page["participant"]["audience"],
          do: {actor["role"] <> " · " <> actor["scope"], Jason.encode!(actor)}

    Enum.uniq_by(options ++ imported, &elem(&1, 1))
  end

  defp prune_bindings(b, d),
    do: %{
      "roles" => Map.take(b["roles"], Enum.map(d["role_requirements"], & &1["key"])),
      "departments" =>
        Map.take(
          b["departments"],
          Enum.map(Enum.filter(d["bindings"], &(&1["type"] == "department")), & &1["key"])
        ),
      "budgets" =>
        Map.take(
          b["budgets"] || %{},
          Enum.map(Enum.filter(d["bindings"], &(&1["type"] == "budget")), & &1["key"])
        )
    }

  defp denied(socket),
    do:
      socket
      |> put_flash(:error, "Modelo indisponível ou sem permissão nesta organização.")
      |> push_navigate(to: ~p"/o/#{socket.assigns.current_scope.organization.slug}")

  defp json(value), do: Interchange.encode(value)
  defp classification_label("restricted"), do: "Restrita"
  defp classification_label(_), do: "Interna"
  defp scope_label("assigned_user"), do: "Pessoa atribuída ao formulário"
  defp scope_label("participant"), do: "Participante com relacionamento verificado"
  defp scope_label("workflow_department"), do: "Departamento fixo do fluxo"
  defp scope_label("requester"), do: "Próprio solicitante"
  defp scope_label(_), do: "Departamento atribuído"
  defp action_label("simulate_notification"), do: "Notificação simulada"
  defp action_label(_), do: "Provisionamento simulado"
  defp behavior_label("success"), do: "Sucesso"
  defp behavior_label("fail_once"), do: "Falha na primeira tentativa"
  defp behavior_label(_), do: "Falha"

  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      navigation={@workspace_navigation}
      unsaved={@unsaved}
      guard_departure
    >
      <div
        :if={@draft}
        id="workflow-editor"
        data-default-panel={
          if @draft.published_version_id, do: "template-review", else: "authoring-overview"
        }
      >
        <InstantflowWeb.CaseCreation.recovery
          :if={@draft.published_version_id}
          actor={@current_scope}
          source={{:publication, @draft.workflow_id, @draft.published_version_id}}
          event="start-published-record"
        />
        <div id="editor-navigation-controller" phx-hook="EditorNavigation" phx-update="ignore"></div>
        <span
          :if={@diagnostic_focus}
          id={"publication-focus-#{@diagnostic_focus.sequence}"}
          phx-mounted={focus_command(@diagnostic_focus.id)}
        ></span>
        <div class="page-heading" id="authoring-heading">
          <div>
            <.link
              id="editor-back"
              navigate={~p"/o/#{@current_scope.organization.slug}/modelos"}
            >Modelos de fluxo</.link><h1>{@draft.definition["name"]}</h1><p>
              Revisão {@draft.revision} · {if @draft.published_version_id,
                do: "Publicado",
                else: "Rascunho"}
            </p>
            <p id="authoring-save-state" role="status">
              <%= cond do %>
                <% @conflict != nil -> %>
                  Conflito: compare as alterações antes de continuar.
                <% @unsaved -> %>
                  Alterações não salvas. Salve cada formulário antes de publicar.
                <% @draft.published_version_id != nil -> %>
                  Versão publicada. Clone o modelo para editar uma nova versão.
                <% true -> %>
                  Sem alterações locais pendentes.
              <% end %>
            </p>
          </div>
          <.link id="editor-open-review" href="#template-review" class="btn">
            {if @draft.published_version_id, do: "Ver publicação", else: "Revisar publicação"}
            <span :if={@review_errors != []} class="editor-issue-count">{issue_count(
              length(@review_errors)
            )}</span>
            <.icon name="hero-arrow-right" />
          </.link>
        </div>
        <section
          :if={map_size(@pending_forms) > 0}
          id="pending-authoring-forms"
          class="card template-section"
          aria-label="Formulários com alterações pendentes"
        >
          <h2>Alterações não salvas</h2>
          <p>Salvar um formulário mantém as alterações dos demais.</p>
          <div :for={{name, _params} <- @pending_forms} id={"pending-form-#{name}"}>
            <.link href={form_anchor(name)} phx-click={if name == "item", do: "resume-item"}>{form_label(
              name
            )}</.link>
            <button
              id={"discard-form-#{name}"}
              type="button"
              class="btn"
              phx-click="discard-form"
              phx-value-form={name}
              data-confirm="Descartar somente as alterações deste formulário?"
            >Descartar alterações</button>
          </div>
        </section>
        <section :if={@conflict} id="draft-conflict" role="alert" class="card template-section">
          <h2>O rascunho foi alterado</h2><p>
            A versão salva está na revisão {@conflict.revision}. Suas alterações não foram aplicadas. Compare e copie o que deseja preservar antes de recarregar.
          </p>
          <div id="conflict-diff" phx-update="stream">
            <article :for={{id, change} <- @streams.conflicts} id={id}>
              <strong>{change.path}</strong><div class="diff-pair">
                <pre aria-label="Salvo no servidor">{json(change.before)}</pre><pre aria-label="Sua alteração">{json(change.after)}</pre>
              </div>
            </article>
          </div>
          <details>
            <summary>Sua definição para recuperar</summary><pre id="conflict-local-json">{@conflict.json}</pre>
          </details>
          <button
            id="reload-draft"
            class="btn"
            phx-click="reload"
            data-confirm="Suas alterações locais serão descartadas. Recarregar?"
          >Recarregar versão salva</button>
        </section>
        <div id="editor-layout" class="editor-layout">
          <details
            id="editor-sections"
            open
            phx-mounted={JS.ignore_attributes(["open", "data-show-context"])}
          >
            <summary>
              Seção <span id="editor-section-name" phx-update="ignore">Identificação</span>
            </summary>
            <p class="editor-scroll-context">
              <strong>{@draft.definition["name"]}</strong>
              <span>{cond do
                @conflict -> "Conflito de revisão"
                @unsaved -> "Alterações não salvas"
                @draft.published_version_id -> "Publicado"
                true -> "Rascunho salvo"
              end} · Revisão {@draft.revision}</span>
            </p>
            <nav id="authoring-navigation" aria-label="Seções do editor">
              <.link
                :for={{id, label} <- @editor_sections}
                id={"section-link-#{id}"}
                href={"#" <> id}
                data-section-name={label}
              >
                {label}
                <span :if={count = @section_errors[id]} class="editor-issue-count">{issue_count(count)}</span>
              </.link>
            </nav>
          </details>
          <div id="editor-content" class="editor-content">
            <section id="panel-authoring-overview" data-editor-panel="authoring-overview">
              <h2 id="authoring-overview" tabindex="-1">Identificação</h2><.form
                for={@metadata_form}
                id="template-metadata"
                phx-submit="metadata"
                phx-change="dirty"
              >
                <.input field={@metadata_form[:name]} label="Nome" required maxlength="200" /><.input
                  field={@metadata_form[:description]}
                  type="textarea"
                  label="Descrição"
                  maxlength="10000"
                /><.input
                  field={@metadata_form[:template_version]}
                  label="Versão do autor (ex.: 1.0.0)"
                  required
                  pattern="[0-9]+\.[0-9]+\.[0-9]+"
                />
                <button id="save-metadata" class="btn" disabled={@draft.published_version_id != nil}>Salvar identificação</button>
              </.form>
            </section>
            <section id="panel-authoring-people" data-editor-panel="authoring-people">
              <h2 id="authoring-people" tabindex="-1">Quem desempenha cada papel</h2><p>
                Associe os papéis do processo aos papéis da organização. Em <.link navigate={
                  ~p"/o/#{@current_scope.organization.slug}/equipe#team-roles"
                }>Equipe</.link>,
                você pode criar papéis e atribuí-los às pessoas por departamento.
              </p><.form
                for={@mapping_form}
                id="template-mappings"
                phx-submit="bindings"
                phx-change="dirty"
              >
                <.input
                  :for={role <- @draft.definition["role_requirements"]}
                  name={"mapping[roles][#{role["key"]}][]"}
                  id={"mapping-role-#{role["key"]}"}
                  type="select"
                  multiple
                  label={role["label"]}
                  options={@local_roles}
                  value={
                    get_in(@mapping_form.params, ["roles", role["key"]]) ||
                      @draft.bindings["roles"][role["key"]] || []
                  }
                />
                <.input
                  :for={
                    binding <-
                      Enum.filter(@draft.definition["bindings"], &(&1["type"] == "department"))
                  }
                  name={"mapping[departments][#{binding["key"]}]"}
                  id={"mapping-department-#{binding["key"]}"}
                  type="select"
                  label={binding["label"]}
                  options={@department_options}
                  prompt="Não resolvido"
                  value={
                    get_in(@mapping_form.params, ["departments", binding["key"]]) ||
                      @draft.bindings["departments"][binding["key"]]
                  }
                />
                <.input
                  :for={
                    binding <- Enum.filter(@draft.definition["bindings"], &(&1["type"] == "budget"))
                  }
                  name={"mapping[budgets][#{binding["key"]}]"}
                  id={"mapping-budget-#{binding["key"]}"}
                  type="select"
                  label={binding["label"]}
                  options={@budget_options}
                  prompt="Selecione um orçamento local"
                  value={
                    get_in(@mapping_form.params, ["budgets", binding["key"]]) ||
                      get_in(@draft.bindings, ["budgets", binding["key"]])
                  }
                />
                <.input
                  name="mapping[assignment]"
                  id="mapping-assignment"
                  type="select"
                  label="Departamento de atribuição inicial"
                  options={
                    Enum.map(
                      Enum.filter(@draft.definition["bindings"], &(&1["type"] == "department")),
                      &{&1["label"], &1["key"]}
                    )
                  }
                  value={
                    @mapping_form.params["assignment"] ||
                      @draft.definition["assignment"]["department_binding"]
                  }
                />
                <button id="save-mappings" class="btn" disabled={@draft.published_version_id != nil}>Salvar mapeamentos</button>
              </.form>
            </section>
            <section
              data-editor-panel="authoring-stages"
              tabindex="-1"
              id="authoring-stages"
              class="card template-section"
            >
              <h2>Etapas e caminhos</h2>
              <div class="graph-toolbar">
                <.form for={@graph_form} id="graph-focus-form" phx-change="focus-stage">
                  <.input
                    field={@graph_form[:stage]}
                    type="select"
                    label="Inspecionar etapa"
                    options={@stage_options}
                    prompt="Todas as etapas"
                  />
                </.form>
              </div>
              <.workflow_graph
                graph_width={@graph_width}
                graph_height={@graph_height}
                streams={@streams}
                inspected_stage={@inspected_stage}
              />
            </section>
            <HandoffPanel.panel
              form={@handoff_form}
              definition={@draft.definition}
              mapped_departments={@draft.bindings["departments"] || %{}}
              department_names={Map.new(@department_options, fn {name, id} -> {id, name} end)}
              selected={@selected_handoff}
              preview={@handoff_preview}
              error={@handoff_error}
              published={@draft.published_version_id != nil}
              pending={Map.has_key?(@pending_forms, "handoff")}
              custom={@handoff_custom}
            />
            <section
              class="card template-section"
              id="panel-authoring-items"
              data-editor-panel="authoring-items"
            >
              <h2 id="authoring-items" tabindex="-1">Formulário e regras do processo</h2>
              <details
                id="item-creation"
                hidden={@item_open?}
                phx-mounted={JS.ignore_attributes("open")}
              >
                <summary>Adicionar item</summary>
                <button
                  :if={is_nil(@draft.published_version_id)}
                  type="button"
                  class="btn"
                  id="new-calendar"
                  phx-click="new-calendar"
                  data-confirm={
                    if Map.has_key?(@pending_forms, "item"),
                      do: "Descartar as alterações do item atual?"
                  }
                >Adicionar calendário</button>
                <button
                  :if={is_nil(@draft.published_version_id)}
                  type="button"
                  class="btn"
                  id="new-budget-binding"
                  phx-click="new-budget-binding"
                  data-confirm={
                    if Map.has_key?(@pending_forms, "item"),
                      do: "Descartar as alterações do item atual?"
                  }
                >Adicionar vínculo de orçamento</button>
                <button
                  :if={is_nil(@draft.published_version_id)}
                  type="button"
                  class="btn"
                  id="new-private-section"
                  phx-click="new-private-section"
                  data-confirm={
                    if Map.has_key?(@pending_forms, "item"),
                      do: "Descartar as alterações do item atual?"
                  }
                >Adicionar seção privativa por responsável</button>
                <.link
                  :if={
                    Instantflow.WorkflowCatalog.Capabilities.enabled?(@draft.definition, "finance")
                  }
                  id="configure-process-budgets"
                  href="#template-finance-account"
                  class="btn"
                >Configurar contas de orçamento para os vínculos deste processo</.link>
                <.form
                  for={@picker}
                  id="authoring-picker"
                  phx-submit="pick"
                  phx-change="preview-picker"
                >
                  <div class="template-grid">
                    <.input
                      field={@picker[:collection]}
                      type="select"
                      label="Tipo de item"
                      options={@collection_options}
                      value={@picker.params["collection"] || @collection}
                    />
                    <div hidden={
                      (@picker.params["collection"] || @collection) not in ~w(fields access)
                    }>
                      <.input
                        field={@picker[:section]}
                        type="select"
                        label="Seção (para campos e permissões)"
                        options={@section_options}
                      />
                    </div>
                    <div hidden={(@picker.params["collection"] || @collection) != "actions"}>
                      <.input
                        field={@picker[:transition]}
                        type="select"
                        label="Transição (para ações)"
                        options={@transition_options}
                      />
                    </div>
                  </div><button
                    id="add-template-item"
                    class="btn"
                    data-confirm={
                      if Map.has_key?(@pending_forms, "item"), do: "Descartar alterações deste item?"
                    }
                  >Preparar novo item</button>
                </.form>
              </details>
              <div id="item-properties" hidden={!@item_open?}>
                <button
                  type="button"
                  class="editor-back-button"
                  id="browse-items"
                  phx-click="browse-items"
                >← Lista de itens</button>
                <h3 id="selected-item" tabindex="-1">
                  {if @original,
                    do: item_label(@draft.definition, @collection, @selected_item, @original),
                    else: "Adicionar #{@collection_label}"}
                </h3>
                <p class="editor-item-meta">
                  {@collection_label} {if @parent not in [nil, ""], do: "· #{@parent}"} {if @original,
                    do: "· #{@original}"}
                </p>
                <.form
                  for={@item_form}
                  id="template-item-form"
                  phx-submit="save-item"
                  phx-change="dirty"
                >
                  <div class="template-grid">
                    <div :if={@collection not in ~w(access actions)}>
                      <.input
                        field={@item_form[:key]}
                        label="Chave estável"
                        required
                        maxlength="64"
                        pattern="[a-z][a-z0-9_]{0,63}"
                        readonly={@original != nil}
                      />
                      <.input field={@item_form[:label]} label="Rótulo" required maxlength="200" />
                    </div>
                    <div :if={@collection == "bindings"}>
                      <.input
                        field={@item_form[:type]}
                        type="select"
                        label="Tipo de vínculo"
                        options={[{"Departamento", "department"}, {"Orçamento", "budget"}]}
                        disabled={@original != nil}
                      />
                      <input
                        :if={@original}
                        type="hidden"
                        name={@item_form[:type].name}
                        value={@item_form[:type].value}
                      />
                      <p :if={@item_form[:type].value == "budget"}>
                        Depois de salvar o vínculo, selecione a conta local em <.link href="#authoring-people">Pessoas e permissões</.link>.
                      </p>
                    </div>
                    <div :if={@collection == "stages"}>
                      <.input field={@item_form[:initial]} type="checkbox" label="Etapa inicial" /><.input
                        field={@item_form[:terminal]}
                        type="checkbox"
                        label="Etapa final"
                      />
                    </div>
                    <div :if={@collection == "roles"}>
                      <.input
                        field={@item_form[:creates]}
                        type="checkbox"
                        label="Papel pode criar solicitações"
                      />
                    </div>
                    <div :if={@collection == "communications"} id="communication-authoring">
                      <.input
                        field={@item_form[:recipient_relationship]}
                        type="select"
                        label="Vínculo destinatário"
                        options={@relationship_options}
                      />
                      <.input
                        field={@item_form[:message_fields]}
                        type="select"
                        multiple
                        label="Somente estes campos serão compartilhados"
                        options={@field_options}
                      />
                      <.input
                        field={@item_form[:manager_roles]}
                        type="select"
                        multiple
                        label="Papéis autorizados a liberar"
                        options={@actor_options.roles}
                      />
                      <.input
                        field={@item_form[:department_binding]}
                        label="Chave do departamento vinculado"
                      />
                      <.input
                        field={@item_form[:behavior]}
                        type="select"
                        label="Simulação"
                        options={Enum.map(~w(success fail_once failure ambiguous), &{&1, &1})}
                      />
                    </div>
                    <div :if={@collection == "participants"}>
                      <.input
                        field={@item_form[:kind]}
                        type="select"
                        label="Tipo de participante"
                        options={[
                          {"Externo", "external"},
                          {"Solicitante", "requester"},
                          {"Sujeito", "subject"}
                        ]}
                      />
                      <.input
                        field={@item_form[:candidate_roles]}
                        type="select"
                        multiple
                        label="Papéis elegíveis para o relacionamento (sem conceder acesso)"
                        options={@actor_options.roles}
                      />
                      <.input
                        field={@item_form[:manager_roles]}
                        type="select"
                        multiple
                        label="Papéis que verificam o relacionamento"
                        options={@actor_options.roles}
                      />
                      <.input
                        field={@item_form[:department_binding]}
                        label="Chave do departamento verificador"
                      />
                    </div>
                    <div :if={@collection == "sections"}>
                      <.input
                        field={@item_form[:classification]}
                        type="select"
                        label="Classificação"
                        options={[{"Interna", "internal"}, {"Restrita", "restricted"}]}
                      />
                    </div>
                    <InstantflowWeb.AssignmentAuthoringComponents.section
                      :if={@collection == "sections"}
                      form={@item_form}
                      choices={@actor_options}
                      custom_managers={@custom_assignment_managers}
                      stages={@stage_options}
                    />
                    <div :if={@collection == "fields"}>
                      <.input
                        field={@item_form[:type]}
                        type="select"
                        label="Tipo do campo"
                        options={@field_types}
                      /><.input
                        field={@item_form[:options]}
                        type="textarea"
                        label="Opções (uma por linha; apenas para escolhas)"
                      /><.input
                        field={@item_form[:currency]}
                        label="Moeda (apenas para dinheiro)"
                        maxlength="3"
                      /><p>
                        Referências exigem um relacionamento declarado e verificado. Arquivos exigem envio privado, vínculo autorizado e revisão manual.
                      </p>
                      <.input
                        field={@item_form[:reference_target]}
                        type="select"
                        label="Alvo (apenas para referência de diretório)"
                        options={[
                          {"Não configurado", ""},
                          {"Participante", "participant"},
                          {"Sujeito autenticado", "subject"}
                        ]}
                      />
                      <.input
                        field={@item_form[:reference_relationship]}
                        label="Chave do relacionamento de referência"
                      />
                      <InstantflowWeb.DocumentAuthoringComponents.review
                        form={@item_form}
                        assignment_options={@assignment_options}
                        role_options={@actor_options.roles}
                        department_bindings={@actor_options.departments}
                      />
                    </div>
                    <ActorSelectorComponents.section_access
                      :if={@collection == "access"}
                      form={@item_form}
                      choices={@actor_options}
                      assignments={@assignment_options}
                      relationships={@relationship_options}
                      stages={@stage_options}
                    />
                    <InstantflowWeb.ViewAuthoringComponents.settings
                      :if={@collection == "views"}
                      form={@item_form}
                      fields={@field_options}
                      view_fields={@view_fields}
                      roles={@actor_options.roles}
                      assignments={@assignment_options}
                      original={@selected_item}
                      locked={@draft.published_version_id != nil || @conflict != nil}
                    />
                    <div :if={@collection == "actions"}>
                      <.input
                        field={@item_form[:type]}
                        type="select"
                        label="Ação simulada"
                        options={[
                          {"Notificação simulada", "simulate_notification"},
                          {"Provisionamento simulado", "simulate_provisioning"},
                          {"Pagamento simulado", "simulate_payment"}
                        ]}
                      /><.input
                        field={@item_form[:behavior]}
                        type="select"
                        label="Resultado simulado"
                        options={[
                          {"Sucesso", "success"},
                          {"Falha na primeira tentativa", "fail_once"},
                          {"Falha", "failure"}
                        ]}
                      />
                    </div>
                    <div :if={@collection == "transitions"}>
                      <.input
                        field={@item_form[:from]}
                        type="select"
                        label="Origem"
                        options={@stage_options}
                      /><.input
                        field={@item_form[:to]}
                        type="select"
                        label="Destino"
                        options={@stage_options}
                      /><.input
                        field={@item_form[:kind]}
                        type="select"
                        label="Tipo de transição"
                        options={[
                          {"Avançar", "forward"},
                          {"Pedir correção", "correction"},
                          {"Reenviar", "resubmission"},
                          {"Rejeitar", "rejection"},
                          {"Cancelar", "cancellation"},
                          {"Reabrir", "reopening"}
                        ]}
                      />
                      <ActorSelectorComponents.transition_permissions
                        form={@item_form}
                        choices={@actor_options}
                        actors={@selected_item["actors"] || []}
                        relationships={@relationship_options}
                        assignments={@assignment_options}
                      />
                      <ActorSelectorComponents.selector
                        field={@item_form[:department_binding]}
                        choices={@actor_options}
                        source={:departments}
                        label="Departamento responsável após a transição"
                        prompt="Manter o departamento atual"
                      /><.input
                        field={@item_form[:required_fields]}
                        type="select"
                        multiple
                        label="Campos obrigatórios para avançar"
                        options={@field_options}
                      />
                    </div>
                    <InstantflowWeb.BudgetAuthoringComponents.effect
                      :if={@collection == "transitions"}
                      form={@item_form}
                      budgets={@budget_binding_options}
                      amounts={@amount_options}
                      quantities={@quantity_options}
                    />
                    <div :if={@collection == "transitions"}>
                      <.input
                        field={@item_form[:reset_enabled]}
                        type="checkbox"
                        label="Invalidação explícita nesta transição"
                      />
                      <.input
                        field={@item_form[:reset_sections]}
                        type="select"
                        multiple
                        label="Seções a limpar"
                        options={@section_options}
                      />
                      <.input
                        field={@item_form[:invalidate_approvals]}
                        type="select"
                        multiple
                        label="Seções de aprovação a invalidar"
                        options={@section_options}
                      />
                      <.input
                        field={@item_form[:require_reason]}
                        type="checkbox"
                        label="Exigir motivo"
                        value={if @item_form[:finance_operation].value == "reverse", do: true}
                        disabled={@item_form[:finance_operation].value == "reverse"}
                      /><.input
                        field={@item_form[:disallow_requester]}
                        type="checkbox"
                        label="Impedir aprovação pelo próprio solicitante"
                      /><.input
                        field={@item_form[:finance_sensitive]}
                        type="checkbox"
                        label="Decisão financeira sensível"
                        value={
                          if @item_form[:finance_operation].value in ~w(reserve reverse), do: true
                        }
                        disabled={@item_form[:finance_operation].value in ~w(reserve reverse)}
                      /><.input
                        field={@item_form[:history_visibility]}
                        type="select"
                        label="Visibilidade do histórico"
                        options={[{"Participantes", "participants"}, {"Somente atores", "actors"}]}
                      />
                      <InstantflowWeb.GuardAuthoringComponents.condition
                        form={@item_form}
                        definition={@draft.definition}
                        fields={@field_options}
                        communications={@communication_options}
                      />
                    </div>
                  </div><button
                    id="save-template-item"
                    class="btn primary"
                    disabled={@draft.published_version_id != nil or @conflict != nil}
                    phx-disable-with="Salvando…"
                  >Salvar item no rascunho</button>
                </.form>
              </div>
              <div id="item-library" hidden={@item_open?}>
                <h3 id="item-library-title" tabindex="-1">Itens do modelo</h3>
                <button
                  :if={@original || Map.has_key?(@pending_forms, "item")}
                  id="resume-item"
                  class="btn"
                  type="button"
                  phx-click="resume-item"
                >Retomar {@collection_label} {@original}</button>
                <.form
                  id="item-library-filter"
                  for={@item_filter}
                  phx-change="filter-items"
                  phx-submit="filter-items"
                >
                  <.input
                    field={@item_filter[:collection]}
                    type="select"
                    label="Tipo de item"
                    options={[{"Todos os tipos", ""} | @collection_options]}
                  />
                </.form>
                <p :if={@items_empty?} id="item-library-empty" role="status">
                  Nenhum item deste tipo no modelo.
                </p>
                <div id="template-items" phx-update="stream" class="template-items">
                  <article :for={{id, item} <- @streams.items} id={id} class="request-row">
                    <button
                      id={"edit-#{item.id}"}
                      class="item-identity"
                      phx-click="edit"
                      phx-value-collection={item.collection}
                      phx-value-parent={item.parent}
                      phx-value-key={item.key}
                      data-confirm={
                        if Map.has_key?(@pending_forms, "item"),
                          do: "Descartar alterações deste item?"
                      }
                    ><small>{item.kind}</small><strong>{item.label}</strong><small>{item.detail}</small></button>
                    <details class="item-options">
                      <summary aria-label={"Opções de #{item.label}"}>Opções</summary>
                      <div :if={item.collection == "stages"} class="flex gap-2">
                        <button
                          id={"move-up-#{item.id}"}
                          class="btn"
                          phx-click="move-stage"
                          phx-value-key={item.key}
                          phx-value-direction="up"
                          aria-label={"Mover #{item.label} para cima"}
                          disabled={item.first? or @draft.published_version_id != nil}
                        >
                          Subir
                        </button>
                        <button
                          id={"move-down-#{item.id}"}
                          class="btn"
                          phx-click="move-stage"
                          phx-value-key={item.key}
                          phx-value-direction="down"
                          aria-label={"Mover #{item.label} para baixo"}
                          disabled={item.last? or @draft.published_version_id != nil}
                        >
                          Descer
                        </button>
                      </div><button
                        id={"remove-#{item.id}"}
                        class="btn"
                        phx-click="remove"
                        phx-value-collection={item.collection}
                        phx-value-parent={item.parent}
                        phx-value-key={item.key}
                        disabled={@draft.published_version_id != nil}
                        data-confirm="Remover este item? Referências pendentes impedirão a publicação."
                      >Remover</button>
                    </details>
                  </article>
                </div>
              </div>
            </section>
            <.workspace_panel
              pending_forms={@pending_forms}
              budget_binding_options={@budget_binding_options}
              close_options={@close_options}
              communication_options={@communication_options}
              department_options={@department_options}
              draft={@draft}
              field_options={@field_options}
              finance_account_form={@finance_account_form}
              interface_blocks={@interface_blocks}
              interface_page_form={@interface_page_form}
              interface_pages={@interface_pages}
              participant_audience_options={@participant_audience_options}
              role_options={@actor_options.roles}
              transition_options={@transition_options}
              workspace_form={@workspace_form}
            />
            <section
              data-editor-panel="template-review"
              tabindex="-1"
              class="card template-section"
              id="template-review"
            >
              <h2>Revisão antes de publicar</h2><p :for={warning <- @review_warnings}>{warning}</p><div
                id="publication-errors"
                role="status"
              >
                <p :if={@review_errors != []}>Corrija os pontos abaixo antes de publicar:</p>
                <p :for={{error, index} <- Enum.with_index(@review_errors)}>
                  <.link href={"#" <> error.id} phx-click="publication-error" phx-value-index={index}>{error.message}</.link>
                </p>
              </div>
              <p id="publication-availability" role="status">
                <%= cond do %>
                  <% @draft.published_version_id != nil -> %>
                    <strong id="published-version" data-version-id={@draft.published_version_id}>Versão {@published_number} publicada.</strong>
                    Clone-a na lista de modelos para continuar editando.
                  <% @conflict != nil -> %>
                    Resolva o conflito de revisão antes de publicar.
                  <% @unsaved -> %>
                    Salve ou descarte cada formulário pendente antes de publicar.
                  <% @review_errors != [] -> %>
                    A publicação ficará disponível após corrigir os pontos da revisão.
                  <% true -> %>
                    Pronto para revisar e confirmar a publicação.
                <% end %>
              </p>
              <.link
                :if={@published_workspace?}
                id="open-published-process"
                class="btn primary"
                navigate={~p"/o/#{@current_scope.organization.slug}/processos/#{@draft.workflow_id}"}
              >Abrir processo publicado</.link>
              <p
                :if={@draft.published_version_id && !@published_workspace?}
                id="published-process-handoff"
              >
                A equipe com acesso pode abrir o processo em Processos.
              </p>
              <.form
                :if={@first_record == :record}
                for={@creation_form}
                id="start-published-record-form"
                phx-submit="start-published-record"
                data-case-creation
              >
                <input type="hidden" name="creation_key" value={@creation_form[:creation_key].value} />
                <button id="start-published-record" class="btn" phx-disable-with="Iniciando…">Iniciar registro</button>
              </.form>
              <.link
                :if={match?({:service, _}, @first_record)}
                id="start-published-service"
                class="btn"
                navigate={elem(@first_record, 1)}
              >Preparar atendimento</.link>
              <p :if={@draft.published_version_id} id="published-requesters">
                Quem pode iniciar registros · {Enum.join(@published_requesters, ", ")}.
              </p>
              <p
                :if={@draft.published_version_id && @published_reviewers != []}
                id="published-reviewers"
              >
                Encaminhe a análise a {Enum.join(@published_reviewers, ", ")}. A etapa e a atribuição do registro determinam quem pode agir.
              </p>
              <button
                id="publish-template"
                class="btn primary"
                phx-click="review-publication"
                disabled={
                  @draft.published_version_id != nil or @review_errors != [] or @unsaved or
                    @conflict != nil
                }
              >Publicar versão revisada</button>
              <section
                :if={@publication_confirmation}
                id="publication-confirmation"
                role="group"
                aria-labelledby="publication-confirmation-title"
                class="card"
              >
                <h3 id="publication-confirmation-title">Confirmar publicação</h3>
                <p>
                  Publicar a definição e os mapeamentos revisados? Solicitações existentes manterão suas versões.
                </p>
                <dl id="publication-audience">
                  <dt>Quem pode iniciar registros</dt><dd>
                    {Enum.join(@published_requesters, ", ")}
                  </dd>
                  <dt :if={@published_reviewers != []}>Papéis de análise</dt>
                  <dd :if={@published_reviewers != []}>{Enum.join(@published_reviewers, ", ")}</dd>
                </dl>
                <button
                  id="confirm-publish-template"
                  class="btn primary"
                  phx-click="publish"
                  disabled={
                    @draft.published_version_id != nil or @review_errors != [] or @unsaved or
                      @conflict != nil
                  }
                  phx-disable-with="Publicando…"
                >Confirmar publicação</button>
                <button id="cancel-publish-template" class="btn" phx-click="cancel-publication">Continuar revisão</button>
              </section>
              <details id="review-participants" class="review-disclosure">
                <summary>Prévia de participação</summary>

                <.participant_preview_panel
                  draft={@draft}
                  preview={@preview}
                  preview_form={@preview_form}
                  role_options={@actor_options.roles}
                  stage_options={@stage_options}
                />
              </details>
              <details id="review-changes" class="review-disclosure">
                <summary>Comparação com a versão de origem <span>({@change_count})</span></summary><div
                  id="template-diff"
                  phx-update="stream"
                >
                  <p id="template-diff-empty" class="empty-state">Nenhuma alteração.</p><article
                    :for={{id, change} <- @streams.changes}
                    id={id}
                  >
                    <strong>{change.path}</strong><div class="diff-pair">
                      <pre aria-label="Antes">{json(change.before)}</pre><pre aria-label="Depois">{json(change.after)}</pre>
                    </div>
                  </article>
                </div>
              </details>
              <details id="review-roles" class="review-disclosure">
                <summary>Prévia de papéis</summary><div
                  id="role-preview"
                  phx-update="stream"
                >
                  <article :for={{id, role} <- @streams.roles} id={id} class="role-preview">
                    <h4>{role.label}</h4><p>
                      {if role.creates?,
                        do: "Pode iniciar solicitações conforme o mapeamento local.",
                        else: "Não inicia solicitações."}
                    </p><p :for={section <- role.sections}>
                      {section.label} · {classification_label(section.classification)} · {scope_label(
                        section.scope
                      )} · Leitura: {if section.read?,
                        do: "sim",
                        else: "não"} · Edição: {Enum.join(section.edits, ", ")}
                    </p><p :for={transition <- role.transitions}>
                      {transition.label}: {transition.from} → {transition.to} · {scope_label(
                        transition.scope
                      )}
                    </p>
                  </article>
                </div>
              </details>
              <button id="export-draft" class="btn" phx-click="export">Revisar exportação do rascunho</button>
              <section :if={@export} id="draft-export-preview" class="card template-section">
                <h2>Exportação: {@export.status}</h2><p>
                  Somente a definição. Rótulos e regras podem revelar práticas internas; revise antes de compartilhar.
                </p><p>SHA-256: <code>{@export.digest}</code></p><pre id="draft-export-json">{@export.json}</pre><a
                  id="download-draft"
                  class="btn"
                  href={"data:application/json;charset=utf-8," <> URI.encode(@export.json, &URI.char_unreserved?/1)}
                  download="modelo-rascunho.json"
                >Baixar rascunho revisado</a>
              </section>
            </section>
            <section
              id="advanced-template"
              data-editor-panel="advanced-template"
              tabindex="-1"
              class="card template-section"
            >
              <h2>Definição completa (JSON declarativo)</h2><p>
                Todos os recursos do modelo podem ser revisados aqui. Código executável e propriedades desconhecidas são rejeitados.
              </p><.form
                for={@advanced_form}
                id="advanced-template-form"
                phx-submit="advanced"
                phx-change="dirty"
              >
                <.input
                  field={@advanced_form[:json]}
                  type="textarea"
                  label="Definição"
                  maxlength="1048576"
                /><button
                  id="save-advanced-template"
                  class="btn"
                  disabled={@draft.published_version_id != nil}
                >Validar e salvar rascunho</button>
              </.form>
            </section>
          </div>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
