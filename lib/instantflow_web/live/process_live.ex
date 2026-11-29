defmodule InstantflowWeb.ProcessLive do
  use InstantflowWeb, :live_view
  import InstantflowWeb.ProcessComponents
  import InstantflowWeb.ProcessRoutes

  @board_streams [
    :board_cards_0,
    :board_cards_1,
    :board_cards_2,
    :board_cards_3,
    :board_cards_4,
    :board_cards_5,
    :board_cards_6,
    :board_cards_7,
    :board_cards_8,
    :board_cards_9
  ]

  alias Instantflow.{Operations, WorkflowCatalog, WorkflowRuntime}
  alias Instantflow.WorkflowRuntime.ProcessBoardSearch
  alias Instantflow.WorkflowCatalog.{Workspaces, Views}
  alias Instantflow.WorkflowRuntime.BoardVersions
  alias InstantflowWeb.OrderDraft

  def mount(_, _, socket) do
    if connected?(socket),
      do:
        Phoenix.PubSub.subscribe(
          Instantflow.PubSub,
          Instantflow.Finance.topic(socket.assigns.current_scope.organization_id)
        )

    if connected?(socket),
      do:
        Phoenix.PubSub.subscribe(
          Instantflow.PubSub,
          WorkflowRuntime.list_topic(socket.assigns.current_scope)
        )

    if connected?(socket),
      do:
        Phoenix.PubSub.subscribe(
          Instantflow.PubSub,
          Operations.topic(socket.assigns.current_scope)
        )

    {:ok,
     socket
     |> assign(
       page_title: "Processo",
       process_name: "Processo",
       process_description: "",
       pages: [],
       blocks: [],
       page_key: "overview",
       read_filters: %{},
       product_search_form: to_form(%{}, as: :browse),
       resource_search_form: to_form(%{}, as: :browse),
       record_filters: %{},
       ticket_search: "",
       search_page: 1,
       record_view: nil,
       stage_board: Instantflow.WorkflowRuntime.StageBoards.empty(),
       board_columns: [],
       board_count_notice: nil,
       board_review: nil,
       board_action_ids: MapSet.new(),
       record_view_page: 1,
       finance_account_form: to_form(%{}, as: :finance_account),
       allocation_review: nil,
       finance_allocation_form: to_form(%{}, as: :finance_allocation),
       record_form: to_form(%{}, as: :record_filter),
       workflow_id: nil,
       labels: Instantflow.WorkflowCatalog.Workspaces.labels(%{}),
       date: nil,
       visit_id: nil,
       visit: nil,
       operational_archived?: false,
       current_workspace?: true,
       overview_flow_available?: false,
       cart: %{},
       order_review: nil,
       batch_key: Ecto.UUID.generate(),
       print_ticket: nil,
       instant_labels: %{},
       command_key: Ecto.UUID.generate(),
       creation_form: InstantflowWeb.CaseCreation.new_form(),
       product_id: nil,
       product_revision: nil,
       product_form:
         to_form(%{"category" => "Geral", "destination" => "", "active" => true},
           as: :product
         ),
       resource_form: to_form(%{}, as: :resource),
       open_form: to_form(%{}, as: :visit),
       picker_catalog: %{},
       picker_query: "",
       picker_page: Operations.ReadModel.empty_page(),
       item_form: to_form(%{"quantity" => "1"}, as: :item),
       batch_form: to_form(%{}, as: :batch),
       checkout_form: to_form(%{}, as: :checkout),
       day_form: to_form(%{}, as: :day)
     )
     |> stream(:cart_items, [])
     |> then(fn socket -> Enum.reduce(@board_streams, socket, &stream(&2, &1, [])) end)}
  end

  def handle_params(params, _, socket) do
    InstantflowWeb.UserAuth.with_validated_scope(socket, &load_params(params, &1))
  end

  defp load_params(params, socket) do
    context = InstantflowWeb.RecordNavigation.context(params["context"])
    id = number(params["id"])

    workflow_id =
      number(params["workflow_id"]) ||
        Operations.workflow_for_visit(socket.assigns.current_scope, id) ||
        Operations.default_workflow(socket.assigns.current_scope)

    case page_version(socket.assigns.current_scope, workflow_id, id) do
      nil ->
        {:noreply,
         push_navigate(socket,
           to: ~p"/o/#{socket.assigns.current_scope.organization.slug}/processos"
         )}

      {version, access} = source ->
        pages = process_pages(socket.assigns.current_scope, version, access)

        page =
          Enum.find(pages, &(&1["key"] == params["page_key"])) ||
            if(is_nil(params["page_key"]), do: hd(pages))

        cond do
          page && Map.has_key?(page, "participant") ->
            {:noreply,
             push_navigate(socket,
               to:
                 ~p"/o/#{socket.assigns.current_scope.organization.slug}/processos/#{workflow_id}/participacao/#{page["key"]}"
             )}

          page ->
            socket =
              if socket.assigns.workflow_id == workflow_id && socket.assigns.visit_id == id,
                do: socket,
                else: OrderDraft.reset(socket)

            {:noreply,
             socket
             |> assign(
               read_filters:
                 if(socket.assigns.workflow_id == workflow_id and socket.assigns.visit_id == id,
                   do: socket.assigns.read_filters,
                   else: %{}
                 ),
               picker_query:
                 if(socket.assigns.visit_id == id, do: socket.assigns.picker_query, else: ""),
               picker_page:
                 if(socket.assigns.visit_id == id,
                   do: socket.assigns.picker_page,
                   else: Operations.ReadModel.empty_page()
                 ),
               allocation_review: nil,
               finance_allocation_form: to_form(%{}, as: :finance_allocation),
               visit_id: id,
               workflow_id: workflow_id,
               page_key: page["key"],
               record_view: context["view"] || params["view"],
               record_view_page: context["view_page"] || 1,
               record_filters: context["filters"] || %{},
               ticket_search: String.trim(context["ticket_search"] || "") |> String.slice(0, 100),
               search_page: number(context["search_page"]) || 1,
               print_ticket: nil
             )
             |> then(fn state ->
               stream(state, :cart_items, Map.values(state.assigns.cart), reset: true)
             end)
             |> load(source, pages)
             |> focus_ticket(context["focus_ticket"])}

          access == :record_history ->
            context =
              context
              |> Map.put_new("view", params["view"])
              |> Map.put("page_key", BoardVersions.default_key())

            {:noreply,
             push_navigate(socket,
               to:
                 InstantflowWeb.RecordNavigation.process_path(
                   socket.assigns.current_scope,
                   workflow_id,
                   context
                 )
             )}

          true ->
            {:noreply,
             push_navigate(socket,
               to:
                 ~p"/o/#{socket.assigns.current_scope.organization.slug}/processos/#{workflow_id}"
             )}
        end
    end
  end

  def handle_event(event, params, socket)
      when event in ~w(board-review board-targets board-review-change board-confirm board-cancel board-refresh-review board-receipt) do
    InstantflowWeb.BoardRelease.handle(
      InstantflowWeb.ProcessBoardReview,
      event,
      params,
      socket,
      &load/1
    )
  end

  # A record-only landing cannot run the separate service or finance commands.
  # A pinned service URL reauthorizes the named visit through Operations.
  def handle_event(event, _, %{assigns: %{record_history_only?: true}} = socket)
      when event not in ~w(record-view-page record-presentation record-filters ticket-search ticket-search-page clear-ticket-search locate-ticket board-card-page board-columns-page board-versions-page record-page heartbeat reconcile) do
    {:noreply, socket}
  end

  def handle_event("operational-filter", %{"kind" => kind, "browse" => params}, socket)
      when kind in ~w(products resources) do
    query = String.slice(params["query"] || "", 0, 100)

    filters =
      socket.assigns.read_filters
      |> Map.put(kind <> "_query", query)
      |> Map.put(kind <> "_page", 1)

    {:noreply, socket |> assign(:read_filters, filters) |> load()}
  end

  def handle_event("search-items", %{"query" => query}, socket) when is_binary(query) do
    {:noreply, load_picker(socket, String.slice(query, 0, 100), 1)}
  end

  def handle_event("picker-page", %{"page" => page}, socket) do
    {:noreply, load_picker(socket, socket.assigns.picker_query, page)}
  end

  def handle_event("operational-page", %{"kind" => kind, "page" => page}, socket)
      when kind in ~w(products resources consumption batches) do
    {:noreply,
     socket
     |> assign(:read_filters, Map.put(socket.assigns.read_filters, kind <> "_page", page))
     |> load()}
  end

  def handle_event("record-view-page", %{"page" => page}, socket) do
    {:noreply,
     socket
     |> assign(
       record_view_page: page,
       record_view: nil,
       record_filters: %{},
       record_form: to_form(%{}, as: :record_filter)
     )
     |> navigate_records()}
  end

  def handle_event("record-presentation", %{"view" => key}, socket) do
    if Enum.any?(socket.assigns.record_view_options, fn {_, value} -> value == key end) do
      params = Map.put(socket.assigns.record_filters, "view", key)
      handle_event("record-filters", %{"record_filter" => params}, socket)
    else
      {:noreply, load(socket)}
    end
  end

  def handle_event("record-filters", %{"record_filter" => params}, socket) do
    previous = socket.assigns.stage_board.version
    view = params["view"]
    current = socket.assigns.record_view
    changed_view? = view != current
    changed_version? = previous && params["version_id"] != to_string(previous.id)
    filters = Map.take(params, ~w(query stage fields assigned_to version_id))
    filters = if changed_view?, do: Map.delete(filters, "version_id"), else: filters

    filters =
      if changed_view? or changed_version? do
        Map.merge(filters, %{"stage" => "", "fields" => %{}, "assigned_to" => ""})
      else
        filters
      end

    {:noreply,
     socket
     |> assign(
       record_filters: filters,
       record_view:
         if(changed_version? && !changed_view?, do: BoardVersions.default_key(), else: view),
       record_form: to_form(filters, as: :record_filter)
     )
     |> navigate_records()}
  end

  def handle_event("ticket-search", %{"ticket_search" => %{"query" => query}}, socket)
      when is_binary(query) do
    {:noreply,
     socket
     |> assign(ticket_search: query |> String.trim() |> String.slice(0, 100), search_page: 1)
     |> navigate_records()}
  end

  def handle_event("ticket-search-page", %{"page" => page}, socket) do
    {:noreply, socket |> assign(:search_page, number(page) || 1) |> navigate_records()}
  end

  def handle_event("clear-ticket-search", _, socket) do
    {:noreply, socket |> assign(ticket_search: "", search_page: 1) |> navigate_records()}
  end

  def handle_event("locate-ticket", %{"id" => id, "view" => view}, socket) do
    with true <- socket.assigns.record_view_type == "board",
         {:ok, target} <-
           ProcessBoardSearch.locate(
             socket.assigns.current_scope,
             socket.assigns.workflow_id,
             number(id),
             view
           ) do
      filters = %{
        "version_id" => to_string(target.version_id),
        "stage" => target.stage,
        "column_pages" => %{target.stage => to_string(target.card_page)}
      }

      {:noreply,
       socket
       |> assign(record_view: target.view, record_view_page: 1, record_filters: filters)
       |> navigate_records(id)}
    else
      _ ->
        {:noreply,
         socket |> load() |> put_flash(:error, "Este registro já não está disponível no quadro.")}
    end
  end

  def handle_event("board-card-page", params, socket) do
    column = Enum.find(socket.assigns.board_columns, &(&1.id == params["stage"]))

    if column && current_board?(socket, params["version_id"]) do
      pages = Map.get(socket.assigns.record_filters, "column_pages", %{})

      filters =
        Map.put(
          socket.assigns.record_filters,
          "column_pages",
          Map.put(pages, column.id, params["page"])
        )

      {:noreply, socket |> assign(:record_filters, filters) |> navigate_records()}
    else
      {:noreply, load(socket)}
    end
  end

  def handle_event("board-columns-page", params, socket) do
    if current_board?(socket, params["version_id"]) do
      filters = socket.assigns.record_filters |> Map.put("columns_page", params["page"])
      {:noreply, socket |> assign(:record_filters, filters) |> navigate_records()}
    else
      {:noreply, load(socket)}
    end
  end

  def handle_event("board-versions-page", params, socket) do
    filters =
      socket.assigns.record_filters
      |> Map.delete("version_id")
      |> Map.put("version_page", params["page"])
      |> Map.put("column_pages", %{})
      |> Map.put("columns_page", 1)
      |> Map.put("stage", "")
      |> Map.put("fields", %{})

    {:noreply, socket |> assign(:record_filters, filters) |> navigate_records()}
  end

  def handle_event("record-page", %{"page" => page}, socket) do
    {:noreply,
     socket
     |> assign(:record_filters, Map.put(socket.assigns.record_filters, "page", page))
     |> navigate_records()
     |> push_event("results-focus", %{id: "process-results"})}
  end

  def handle_event("finance-create-account", %{"finance_account" => params}, socket) do
    result =
      Instantflow.Finance.create_account(
        socket.assigns.current_scope,
        number(params["department_id"]),
        params["name"]
      )

    {:noreply, finance_result(socket, result)}
  end

  def handle_event("finance-review", %{"finance_allocation" => params}, socket) do
    surface = socket.assigns.finance_surface
    id = number(params["account_id"])

    socket =
      assign(socket,
        finance_allocation_form: to_form(params, as: :finance_allocation),
        allocation_review: nil
      )

    with true <- surface.can_allocate?,
         {name, ^id} <- List.keyfind(surface.account_options, id, 1),
         {:ok, cents} <- allocation_cents(params["reais"]),
         reason when is_binary(reason) <- params["reason"],
         true <- String.length(String.trim(reason)) in 1..2000 do
      review = %{id: id, name: name, cents: cents, reason: reason, key: Ecto.UUID.generate()}
      {:noreply, assign(socket, :allocation_review, review)}
    else
      _ ->
        {:noreply,
         put_flash(socket, :error, "Confira a conta, o valor em reais e o motivo da alocação.")}
    end
  end

  def handle_event("finance-edit", _, socket),
    do: {:noreply, assign(socket, :allocation_review, nil)}

  def handle_event(
        "finance-allocate",
        %{"key" => key},
        %{assigns: %{allocation_review: %{key: key} = review}} = socket
      ) do
    surface = socket.assigns.finance_surface

    if surface.can_allocate? && List.keymember?(surface.account_options, review.id, 1) do
      result =
        Instantflow.Finance.allocate(
          socket.assigns.current_scope,
          review.id,
          review.cents,
          review.reason,
          key
        )

      case result do
        {:ok, _} ->
          {:noreply,
           socket
           |> assign(
             allocation_review: nil,
             finance_allocation_form: to_form(%{}, as: :finance_allocation)
           )
           |> put_flash(:info, "Alocação registrada.")
           |> finance_result(result)}

        error ->
          {:noreply, finance_result(socket, error)}
      end
    else
      {:noreply, assign(socket, :allocation_review, nil)}
    end
  end

  def handle_event("finance-allocate", _, socket), do: {:noreply, socket}

  def handle_event(event, params, socket) when event in ["record-create", "recover-creation"] do
    a = socket.assigns

    path = fn id ->
      ~p"/o/#{a.current_scope.organization.slug}/processos/#{a.workflow_id}/registros/#{id}"
    end

    case InstantflowWeb.CaseCreation.handle(
           event,
           params,
           socket,
           {:process, a.workflow_id},
           path
         ) do
      {:error, _, socket} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Seu acesso ou a configuração do processo não permite iniciar este registro."
         )}

      result ->
        result
    end
  end

  def handle_event("save-product", %{"product" => params}, socket) do
    case Operations.parse_money(params["price"]) do
      {:ok, price} ->
        command = %{
          "operation" => "save_product",
          "name" => params["name"],
          "category" => params["category"],
          "destination" => params["destination"],
          "price" => price,
          "active" => params["active"] == "true"
        }

        command =
          if socket.assigns.product_id,
            do:
              Map.merge(command, %{
                "id" => socket.assigns.product_id,
                "revision" => socket.assigns.product_revision
              }),
            else: command

        case run(socket, command) do
          {:ok, socket, _} ->
            {:noreply,
             socket
             |> assign(
               product_id: nil,
               product_revision: nil,
               product_form:
                 to_form(
                   %{
                     "category" => params["category"],
                     "destination" => params["destination"],
                     "active" => true
                   },
                   as: :product
                 )
             )
             |> load()}

          {:error, socket} ->
            {:noreply, assign(socket, :product_form, to_form(params, as: :product))}
        end

      :error ->
        {:noreply, put_flash(socket, :error, "Informe o preço em reais, por exemplo 25,50.")}
    end
  end

  def handle_event("edit-product", %{"id" => id}, socket) do
    product = Map.get(socket.assigns.product_catalog, number(id))

    if product do
      params = %{
        "name" => product.name,
        "category" => product.category,
        "price" => decimal(product.price),
        "destination" => product.destination,
        "active" => product.active
      }

      {:noreply,
       assign(socket,
         product_id: product.id,
         product_revision: product.revision,
         product_form: to_form(params, as: :product)
       )}
    else
      {:noreply, socket}
    end
  end

  def handle_event("new-product", _, socket),
    do:
      {:noreply,
       assign(socket,
         product_id: nil,
         product_revision: nil,
         product_form:
           to_form(%{"category" => "Geral", "destination" => "", "active" => true},
             as: :product
           )
       )}

  def handle_event("add-resource", %{"resource" => p}, socket),
    do: mutation(socket, %{"operation" => "add_resource", "name" => p["name"]})

  def handle_event("open-visit", %{"visit" => p}, socket) do
    case run(socket, %{
           "operation" => "open_session",
           "resource_id" => number(p["resource_id"]),
           "responsible_actor" => p["responsible_actor"],
           "business_date" => p["business_date"]
         }) do
      {:ok, socket, result} ->
        {:noreply,
         push_patch(socket,
           to:
             session_path(
               socket.assigns.current_scope,
               socket.assigns.workflow_id,
               socket.assigns.pages,
               result["id"]
             )
         )}

      {:error, socket} ->
        {:noreply, socket |> assign(:open_form, to_form(p, as: :visit)) |> load()}
    end
  end

  def handle_event("inspect-order-draft", %{"token" => token}, socket) do
    if socket.assigns.visit && map_size(socket.assigns.cart) == 0,
      do: {:noreply, OrderDraft.inspect_saved(socket, token)},
      else: {:noreply, socket}
  end

  def handle_event(
        "restore-order-draft",
        _,
        %{assigns: %{order_review: %{token: token}}} = socket
      ),
      do: {:noreply, OrderDraft.inspect_saved(socket, token, true)}

  def handle_event("discard-order-draft", _, %{assigns: %{order_review: %{}}} = socket),
    do: {:noreply, OrderDraft.clear(socket)}

  def handle_event(event, _, socket) when event in ~w(restore-order-draft discard-order-draft),
    do: {:noreply, socket}

  def handle_event(event, _, %{assigns: %{order_review: review}} = socket)
      when not is_nil(review) and
             event in ~w(add-item quick-add remove-item submit-batch batch-actor settle),
      do:
        {:noreply,
         put_flash(socket, :error, "Restaure ou descarte o rascunho antes de continuar.")}

  def handle_event("batch-actor", %{"batch" => %{"responsible_actor" => actor}}, socket)
      when is_binary(actor) do
    if OrderDraft.editable?(socket.assigns) do
      form = to_form(%{"responsible_actor" => String.slice(actor, 0, 120)}, as: :batch)
      {:noreply, socket |> assign(:batch_form, form) |> OrderDraft.changed()}
    else
      {:noreply, socket}
    end
  end

  def handle_event("add-item", %{"item" => p}, socket) do
    product =
      Map.get(socket.assigns.picker_catalog, number(p["product_id"]))

    quantity = number(p["quantity"])

    revision = number(p["product_revision"])

    if OrderDraft.editable?(socket.assigns) && product && product.active &&
         (revision == nil || revision == product.revision) && quantity &&
         quantity in 1..999 &&
         map_size(socket.assigns.cart) < 100 do
      id = Ecto.UUID.generate()

      item = %{
        id: id,
        product_id: product.id,
        product_revision: product.revision,
        name: product.name,
        unit_price: product.price,
        destination: product.destination,
        quantity: quantity,
        notes: String.slice(p["notes"] || "", 0, 300)
      }

      {:noreply,
       socket
       |> assign(:cart, Map.put(socket.assigns.cart, id, item))
       |> stream_insert(:cart_items, item)
       |> OrderDraft.changed()}
    else
      {:noreply,
       put_flash(
         socket,
         :error,
         "Selecione um produto ativo e uma quantidade de 1 a 999 (máximo de 100 linhas)."
       )}
    end
  end

  def handle_event("quick-add", %{"id" => id}, socket) do
    handle_event(
      "add-item",
      %{"item" => %{"product_id" => id, "quantity" => "1", "notes" => ""}},
      socket
    )
  end

  def handle_event("remove-item", %{"id" => id}, socket) do
    case Map.pop(socket.assigns.cart, id) do
      {nil, _} ->
        {:noreply, socket}

      {item, cart} ->
        {:noreply,
         socket |> assign(:cart, cart) |> stream_delete(:cart_items, item) |> OrderDraft.changed()}
    end
  end

  def handle_event("submit-batch", %{"batch" => p}, socket) do
    lines =
      socket.assigns.cart
      |> Map.values()
      |> Enum.sort_by(& &1.id)
      |> Enum.map(fn item ->
        %{
          "product_id" => item.product_id,
          "product_revision" => item.product_revision,
          "quantity" => item.quantity,
          "notes" => item.notes
        }
      end)

    case Operations.command(socket.assigns.current_scope, %{
           "operation" => "submit_batch",
           "workflow_id" => socket.assigns.workflow_id,
           "key" => socket.assigns.batch_key,
           "session_id" => socket.assigns.visit_id,
           "responsible_actor" => p["responsible_actor"],
           "lines" => lines
         }) do
      {:ok, _} ->
        {:noreply, socket |> OrderDraft.clear() |> load() |> put_flash(:info, "Lote registrado.")}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, message(reason)) |> load()}
    end
  end

  def handle_event("handoff", %{"id" => id}, socket),
    do: mutation(socket, %{"operation" => "handoff", "batch_id" => number(id)})

  def handle_event("cancel-batch", %{"cancel" => p}, socket),
    do:
      mutation(socket, %{
        "operation" => "cancel_batch",
        "batch_id" => number(p["batch_id"]),
        "reason" => p["reason"]
      })

  def handle_event("print-ticket", %{"id" => id}, socket) do
    case run(socket, %{"operation" => "print_ticket", "batch_id" => number(id)}) do
      {:ok, socket, result} ->
        socket = load(socket)

        batch =
          socket.assigns.visit &&
            Enum.find(socket.assigns.visit.batches, &(&1.id == result["id"]))

        if batch do
          {:noreply,
           socket
           |> assign(:print_ticket, Map.put(batch, :copy, result["copy"]))
           |> push_event("operations:print", %{})}
        else
          {:noreply,
           put_flash(socket, :error, "Abra o atendimento deste ticket antes de imprimir.")}
        end

      {:error, socket} ->
        {:noreply, socket}
    end
  end

  def handle_event("settle", %{"checkout" => p}, socket) do
    if map_size(socket.assigns.cart) > 0 do
      {:noreply,
       put_flash(
         socket,
         :error,
         "Envie ou remova os itens ainda não enviados antes de fechar a conta."
       )}
    else
      mutation(socket, %{
        "operation" => "settle",
        "session_id" => socket.assigns.visit_id,
        "expected_total" => socket.assigns.visit.total,
        "payment_method" => p["payment_method"]
      })
    end
  end

  def handle_event("day", %{"day" => p}, socket) do
    case Date.from_iso8601(p["date"] || "") do
      {:ok, date} ->
        {:noreply, socket |> assign(date: date, day_form: to_form(p, as: :day)) |> load()}

      _ ->
        {:noreply, put_flash(socket, :error, "Selecione uma data válida.")}
    end
  end

  def handle_event("close-day", _, socket),
    do:
      mutation(socket, %{
        "operation" => "close_day",
        "business_date" => Date.to_iso8601(socket.assigns.date)
      })

  def handle_event(event, _, socket) when event in ["heartbeat", "reconcile"],
    do: {:noreply, load(socket)}

  def handle_info(:workspaces_changed, socket), do: {:noreply, load(socket)}
  def handle_info(:reconcile, socket), do: {:noreply, load(socket)}
  def handle_info(:requests_changed, socket), do: {:noreply, load(socket)}
  def handle_info(:operations_changed, socket), do: {:noreply, load(socket)}
  def handle_info(:budgets_changed, socket), do: {:noreply, load(socket)}
  def handle_info(:permissions_changed, socket), do: {:noreply, load(socket)}

  defp current_board?(socket, value) do
    version = socket.assigns.stage_board.version
    version && to_string(version.id) == value
  end

  defp page_version(scope, workflow_id, nil) do
    case Workspaces.get(scope, workflow_id) do
      nil ->
        if historical = Views.board_workspace(scope, workflow_id),
          do: {historical, :record_history}

      current ->
        {current, :workspace}
    end
  end

  defp page_version(scope, workflow_id, session_id) do
    if pinned = Operations.version_for_visit(scope, session_id, workflow_id), do: {pinned, :visit}
  end

  defp load(socket) do
    load(
      socket,
      page_version(
        socket.assigns.current_scope,
        socket.assigns.workflow_id,
        socket.assigns.visit_id
      )
    )
  end

  defp board_page,
    do: %{
      "key" => BoardVersions.default_key(),
      "label" => "Quadro de registros",
      "blocks" => ["records"]
    }

  defp process_pages(_scope, _version, :record_history), do: [board_page()]

  defp process_pages(scope, version, access) do
    pages = Workspaces.pages(version.definition)

    staff_records? =
      Enum.any?(pages, &(!Map.has_key?(&1, "participant") && "records" in &1["blocks"]))

    if access == :workspace && !staff_records? &&
         BoardVersions.available?(scope, version.workflow_id),
       do: pages ++ [board_page()],
       else: pages
  end

  defp load(socket, source, pages \\ nil) do
    if is_nil(source) do
      push_navigate(socket,
        to: ~p"/o/#{socket.assigns.current_scope.organization.slug}/processos"
      )
    else
      {version, access} = source
      pages = pages || process_pages(socket.assigns.current_scope, version, access)
      page = Enum.find(pages, &(&1["key"] == socket.assigns.page_key)) || hd(pages)

      service? =
        page["key"] != BoardVersions.default_key() &&
          (access == :visit || Workspaces.operational?(version.definition))

      socket =
        if is_nil(socket.assigns.date) and service? do
          today = Operations.today(socket.assigns.current_scope)

          assign(socket,
            date: today,
            open_form: to_form(%{"business_date" => Date.to_iso8601(today)}, as: :visit),
            day_form: to_form(%{"date" => Date.to_iso8601(today)}, as: :day)
          )
        else
          socket
        end

      data =
        if service?,
          do:
            Operations.workspace(
              socket.assigns.current_scope,
              socket.assigns.date,
              socket.assigns.workflow_id,
              socket.assigns.visit_id,
              Map.put(socket.assigns.read_filters, "blocks", page["blocks"])
            )

      # A historical session keeps its own pages and business actions. Shared
      # process setup, discovery and new work remain on the current publication.
      blocks =
        cond do
          data && data.archived? && socket.assigns.visit_id &&
              not Workspaces.operational?(version.definition) ->
            ["batches"]

          data && not data.current? ->
            Enum.filter(page["blocks"], &(&1 in ~w(items batches settlement)))

          true ->
            page["blocks"]
        end

      socket =
        socket
        |> assign(
          process_name: version.definition["name"],
          process_description:
            if(access != :record_history, do: version.definition["description"]),
          page_title: version.definition["name"],
          labels: Workspaces.labels(version.definition),
          pages: pages,
          overview_flow_available?: access == :workspace,
          record_history_only?: access == :record_history,
          blocks: blocks,
          page_key: page["key"],
          can_configure:
            service? && Workspaces.allowed?(socket.assigns.current_scope, version, "configure"),
          can_operate:
            service? && Workspaces.allowed?(socket.assigns.current_scope, version, "operate")
        )
        |> load_records(version)
        |> load_ticket_search()
        |> InstantflowWeb.ProcessBoardReview.reconcile()
        |> load_finance(version)

      if data do
        visit =
          if socket.assigns.visit_id,
            do:
              Operations.visit(
                socket.assigns.current_scope,
                socket.assigns.visit_id,
                socket.assigns.workflow_id,
                socket.assigns.read_filters
              )

        products = data.products
        archived? = if visit, do: visit.archived?, else: data.archived?

        resources =
          Enum.map(data.resources, fn r ->
            Map.put(r, :session, Enum.find(data.sessions, &(&1.resource_id == r.id)))
          end)

        socket
        |> assign(
          authorized: true,
          operational_archived?: archived?,
          current_workspace?: data.current?,
          can_configure:
            data.current? and not data.archived? and
              Workspaces.allowed?(socket.assigns.current_scope, version, "configure"),
          workflow_id: data.version.workflow_id,
          read_pages:
            data.pagination
            |> Map.put(
              :consumption,
              if(data.report, do: data.report.pagination, else: Operations.ReadModel.empty_page())
            )
            |> Map.put(
              :batches,
              if(visit, do: visit.pagination, else: Operations.ReadModel.empty_page(10))
            ),
          product_search_form:
            to_form(%{"query" => socket.assigns.read_filters["products_query"] || ""},
              as: :browse
            ),
          resource_search_form:
            to_form(%{"query" => socket.assigns.read_filters["resources_query"] || ""},
              as: :browse
            ),
          product_catalog: Map.new(data.products, &{&1.id, &1}),
          visit: visit,
          report: data.report,
          timezone: socket.assigns.current_scope.organization.timezone,
          instant_labels: operational_timestamps(socket, visit, data.report),
          payment_options:
            Instantflow.WorkflowCatalog.OperationalContract.payment_options(
              if(visit, do: visit.version.definition, else: version.definition)
            ),
          labels:
            Workspaces.labels(if(visit, do: visit.version.definition, else: version.definition)),
          can_operate:
            not archived? and
              Workspaces.allowed?(
                socket.assigns.current_scope,
                if(visit, do: visit.version, else: version),
                "operate"
              ),
          resource_options:
            Enum.flat_map(resources, fn r -> if r.session, do: [], else: [{r.name, r.id}] end),
          cart_total:
            Enum.reduce(socket.assigns.cart, 0, fn {_, i}, sum ->
              sum + i.quantity * i.unit_price
            end)
        )
        |> stream(:products, products, reset: true)
        |> load_picker(socket.assigns.picker_query, socket.assigns.picker_page.page)
        |> stream(:resources, resources, reset: true)
        |> stream(:batches, if(visit, do: visit.batches, else: []), reset: true)
        |> stream(
          :consumption,
          Enum.map(
            if(data.report, do: data.report.consumption, else: []),
            &Map.put(&1, :id, &1.product_id)
          ),
          reset: true
        )
        |> then(fn s ->
          s =
            if !OrderDraft.editable?(s.assigns) &&
                 (s.assigns.order_review || s.assigns.cart != %{}),
               do: if(visit, do: OrderDraft.clear(s), else: OrderDraft.reset(s)),
               else: s

          if visit && s.assigns.batch_form.params == %{},
            do:
              assign(
                s,
                :batch_form,
                to_form(%{"responsible_actor" => Operations.actor_name(visit.session)},
                  as: :batch
                )
              ),
            else: s
        end)
      else
        socket
        |> OrderDraft.reset()
        |> assign(
          authorized: false,
          operational_archived?: false,
          current_workspace?: access == :workspace,
          visit: nil,
          product_catalog: %{},
          cart: %{},
          print_ticket: nil,
          instant_labels: %{}
        )
        |> stream(:cart_items, [], reset: true)
        |> stream(:products, [], reset: true)
        |> stream(:quick_products, [], reset: true)
        |> stream(:picker_products, [], reset: true)
        |> stream(:resources, [], reset: true)
        |> stream(:batches, [], reset: true)
        |> stream(:consumption, [], reset: true)
      end
    end
  end

  defp operational_timestamps(socket, visit, report) do
    batches = if visit, do: visit.batches, else: []
    closed = if report && report.closed, do: [report.closed.inserted_at], else: []

    print =
      if socket.assigns.print_ticket, do: [socket.assigns.print_ticket.inserted_at], else: []

    instants = Enum.map(batches, & &1.inserted_at) ++ closed ++ print

    Instantflow.LocalTime.format_instants(
      instants,
      socket.assigns.current_scope.organization.timezone
    )
  end

  defp record_context(socket) do
    InstantflowWeb.RecordNavigation.context(%{
      "view" => socket.assigns.record_view,
      "view_page" => socket.assigns.record_view_page,
      "ticket_search" => socket.assigns.ticket_search,
      "search_page" => if(socket.assigns.ticket_search != "", do: socket.assigns.search_page),
      "page_key" => socket.assigns.page_key,
      "filters" => socket.assigns.record_filters
    })
  end

  defp focus_ticket(socket, id) do
    if connected?(socket) and socket.assigns.record_view_type == "board" and number(id) do
      push_event(socket, "board-focus-ticket", %{id: id})
    else
      socket
    end
  end

  defp navigate_records(socket, focus_ticket \\ nil) do
    context = Map.put(record_context(socket), "focus_ticket", focus_ticket)

    push_patch(socket,
      to:
        InstantflowWeb.RecordNavigation.process_path(
          socket.assigns.current_scope,
          socket.assigns.workflow_id,
          context
        )
    )
  end

  defp load_records(socket, version) do
    ready? = connected?(socket)

    discovery =
      if ready? and "records" in socket.assigns.blocks,
        do:
          Views.discovery(socket.assigns.current_scope, %{
            "workflow_id" => version.workflow_id,
            "page" => socket.assigns.record_view_page
          }),
        else: %{rows: [], total: 0, page: 1, pages: 1}

    discovery =
      if ready? and "records" in socket.assigns.blocks and discovery.total == 0 do
        Views.empty_board_discovery(socket.assigns.current_scope, version.workflow_id, %{
          "page" => socket.assigns.record_view_page
        })
      else
        discovery
      end

    boards? = Instantflow.BoardRollout.reading?()

    views =
      if boards?, do: discovery.rows, else: InstantflowWeb.BoardRelease.lists(discovery.rows)

    selected =
      if boards?,
        do: select_presentation(views, socket.assigns.record_view, socket.assigns.record_filters),
        else: InstantflowWeb.BoardRelease.select_list(views, socket.assigns.record_view)

    result =
      if (ready? and selected) && "records" in socket.assigns.blocks do
        if selected.type == "board" do
          Views.board(
            socket.assigns.current_scope,
            version.workflow_id,
            selected.key,
            socket.assigns.record_filters
          )
        else
          Views.search(
            socket.assigns.current_scope,
            version.workflow_id,
            Map.get(selected, :source_key, selected.key),
            socket.assigns.record_filters
          )
        end
      else
        %{
          columns: [],
          total: 0,
          stages: [],
          rows: [],
          page: 1,
          pages: 1,
          filters: [],
          urgent: 0,
          assignment?: false
        }
      end

    board =
      if selected && selected.type == "board",
        do: result,
        else: Instantflow.WorkflowRuntime.StageBoards.empty()

    presentations =
      if boards?,
        do: presentations(views, selected, board),
        else:
          Enum.map(
            views,
            &Map.merge(&1, %{id: &1.key, selected?: &1.key == selected.key, disambiguate?: false})
          )

    # Ten fixed stream slots bound the rendered stage window. No user-supplied atoms.
    columns =
      board.columns
      |> Enum.with_index()
      |> Enum.map(fn {column, index} ->
        column
        |> Map.delete(:rows)
        |> Map.put(:stream, Enum.at(@board_streams, index))
        |> Map.put(:loaded, length(column.rows))
      end)

    socket =
      Enum.reduce(Enum.with_index(@board_streams), socket, fn {name, index}, state ->
        rows =
          case Enum.at(board.columns, index) do
            nil -> []
            column -> column.rows
          end

        stream(state, name, rows, reset: true, limit: 10)
      end)

    filters =
      if board.version do
        Map.put(socket.assigns.record_filters, "version_id", to_string(board.version.id))
      else
        socket.assigns.record_filters
      end

    form_fields =
      Map.new(result.filters, fn option ->
        selection = get_in(filters, ["fields", option.ref])
        {option.ref, WorkflowRuntime.FilterValue.selected(selection, option.values)}
      end)

    socket
    |> assign(
      board_count_notice: count_notice(socket.assigns, board, columns),
      stage_board: Map.drop(board, [:rows, :columns]),
      board_columns: columns,
      board_action_ids: MapSet.new(for row <- board.rows, row.actionable?, do: row.id),
      record_filters: filters,
      record_view: selected && selected.key,
      record_form:
        to_form(
          Map.merge(filters, %{"fields" => form_fields, "view" => selected && selected.key}),
          as: :record_filter
        ),
      records_loading?: not ready? and "records" in socket.assigns.blocks,
      record_columns: if(board.version, do: [], else: result.columns),
      record_total: result.total,
      record_available: Enum.sum_by(result.stages, & &1.count),
      record_filter_options: result.filters,
      record_urgent: result.urgent,
      record_assignments?: result.assignment?,
      record_page: Map.get(result, :page, 1),
      record_pages: Map.get(result, :pages, 1),
      record_views: Map.delete(discovery, :rows),
      record_view_options: Enum.map(presentations, &{&1.view_label, &1.key}),
      show_board_setup?:
        boards? and ready? and socket.assigns.current_scope.role == "admin" and views == [],
      record_stage_options:
        Enum.map(result.stages, fn stage ->
          label = if board.version, do: "#{stage.label} (#{stage.count})", else: stage.label
          {label, stage.id}
        end),
      record_view_type: if(selected, do: selected.type, else: "table"),
      can_create_record:
        ready? && !socket.assigns.record_history_only? &&
          !Workspaces.operational?(version.definition) &&
          WorkflowCatalog.creatable?(socket.assigns.current_scope, version.workflow_id)
    )
    |> stream(
      :record_presentations,
      presentations,
      reset: true
    )
    |> stream(
      :process_records,
      if(selected && selected.type == "board", do: [], else: result.rows),
      reset: true
    )
  end

  # Avoid announcing every column when a board first opens or changes window.
  # Use only current, authorized labels when totals in the displayed board change.
  defp count_notice(assigns, board, columns) do
    old = assigns.stage_board
    previous = Map.new(assigns.board_columns, &{&1.id, &1.total})

    if board.version && old.version == board.version && old.source == board.source &&
         Enum.map(assigns.board_columns, & &1.id) == Enum.map(columns, & &1.id) do
      changed = Enum.filter(columns, &(previous[&1.id] != &1.total))

      if changed == [] do
        assigns.board_count_notice
      else
        Enum.map_join(changed, ". ", fn column ->
          "#{column.label} · #{column.total} " <> if(column.total == 1, do: "caso", else: "casos")
        end)
      end
    end
  end

  defp load_ticket_search(socket) do
    query = socket.assigns.ticket_search

    results =
      if socket.assigns.record_view_type == "board" and query != "" and connected?(socket) do
        ProcessBoardSearch.search(socket.assigns.current_scope, socket.assigns.workflow_id, %{
          "query" => query,
          "page" => socket.assigns.search_page
        })
      else
        %{rows: [], total: 0, page: 1, pages: 1}
      end

    socket
    |> assign(
      ticket_search_form: to_form(%{"query" => query}, as: :ticket_search),
      search_page: results.page,
      search_results: Map.take(results, [:total, :page, :pages])
    )
    |> then(&assign(&1, :record_navigation, record_context(&1)))
    |> stream(:ticket_matches, results.rows, reset: true)
  end

  defp select_presentation([], _, _), do: nil

  defp select_presentation(_views, "list-" <> source = key, _filters),
    do: %{key: key, source_key: source, type: "table", view_label: "Lista"}

  defp select_presentation(views, requested, filters) do
    # A list bookmark carries its declared key. Only board links carry a
    # publication pin; old pins may use a key outside this discovery page.
    if is_binary(requested) && filters["version_id"] not in [nil, ""] do
      %{key: requested, type: "board", view_label: "Quadro de acompanhamento"}
    else
      Enum.find(views, &(&1.key == requested)) ||
        %{key: BoardVersions.default_key(), type: "board", view_label: "Quadro de acompanhamento"}
    end
  end

  defp presentations([], _, _), do: []

  defp presentations(views, selected, board) do
    canonical = BoardVersions.default_key()
    # Reuse the authored board tab when this pin resolves to that declaration.
    authored = Enum.filter(views, &(&1.type == "board"))

    primary =
      case {board.source, authored} do
        {%{type: "board", key: key}, _} -> Enum.find(authored, &(&1.key == key))
        {nil, [only]} -> only
        _ -> nil
      end

    canonical_view = %{
      id: (primary && primary.key) || canonical,
      key: canonical,
      type: "board",
      view_label: if(primary, do: primary.view_label, else: "Quadro do processo"),
      selected?: selected.type == "board",
      disambiguate?: primary != nil && length(authored) > 1
    }

    # A board-only publication can reuse its authorized row projection as a list.
    # A declared table keeps its existing key, label and links.
    views =
      if Enum.any?(views, &(&1.type == "table")) && !Map.has_key?(selected, :source_key) do
        views
      else
        source =
          Map.get(selected, :source_key) || (board.source && board.source.key) || hd(views).key

        [%{key: "list-" <> source, type: "table", view_label: "Lista"} | views]
      end

    remaining = if primary, do: List.delete(views, primary), else: views

    [
      canonical_view
      | Enum.map(remaining, fn view ->
          view
          |> Map.put(:id, view.key)
          |> Map.put(:selected?, view.type != "board" && selected.key == view.key)
          |> Map.put(
            :disambiguate?,
            Enum.count(views, &(&1.type == view.type)) > 1 || view.type == "board"
          )
        end)
    ]
  end

  defp finance_result(socket, {:ok, _}),
    do: socket |> assign(:command_key, Ecto.UUID.generate()) |> load()

  defp finance_result(socket, {:error, reason}),
    do: socket |> put_flash(:error, message(reason)) |> load()

  defp load_finance(socket, version) do
    data =
      if Enum.any?(socket.assigns.blocks, &(&1 in ~w(finance_setup finance_summary))),
        do: Instantflow.Finance.Surfaces.load(socket.assigns.current_scope, version.workflow_id),
        else: Instantflow.Finance.Surfaces.empty()

    socket
    |> assign(finance_surface: Map.delete(data, :summaries))
    |> stream(:finance_summaries, data.summaries, reset: true)
  end

  defp run(socket, command) do
    command =
      Map.merge(command, %{
        "key" => socket.assigns.command_key,
        "workflow_id" => socket.assigns.workflow_id
      })

    case Operations.command(socket.assigns.current_scope, command) do
      {:ok, result} -> {:ok, assign(socket, :command_key, Ecto.UUID.generate()), result}
      {:error, error} -> {:error, put_flash(socket, :error, message(error))}
    end
  end

  defp mutation(socket, command) do
    case run(socket, command) do
      {:ok, socket, _} -> {:noreply, load(socket)}
      {:error, socket} -> {:noreply, load(socket)}
    end
  end

  defp number(value) when is_binary(value) and byte_size(value) <= 18 do
    case Integer.parse(value) do
      {n, ""} when n > 0 -> n
      _ -> nil
    end
  end

  defp number(_), do: nil

  # Financial allocations support up to ten billion reais. Parse the displayed
  # Brazilian notation directly so the command receives an exact integer.
  defp allocation_cents(text) when is_binary(text) and byte_size(text) <= 32 do
    with %{"whole" => whole, "fraction" => fraction} <-
           Regex.named_captures(
             ~r/\A(?<whole>\d{1,11}|\d{1,3}(?:\.\d{3}){1,3})(?:,(?<fraction>\d{1,2}))?\z/,
             String.trim(text)
           ),
         cents =
           String.to_integer(String.replace(whole, ".", "")) * 100 +
             String.to_integer(String.pad_trailing(fraction, 2, "0")),
         true <- cents in 1..1_000_000_000_000 do
      {:ok, cents}
    else
      _ -> :error
    end
  end

  defp allocation_cents(_), do: :error

  defp decimal(cents),
    do: "#{div(cents, 100)},#{String.pad_leading(Integer.to_string(rem(cents, 100)), 2, "0")}"

  defp message(:forbidden), do: "Seu perfil não tem permissão para esta operação."
  defp message(:duplicate_name), do: "Este nome já está cadastrado."
  defp message(:occupied), do: "Este recurso já tem um atendimento aberto."

  defp message(:pending_handoff),
    do: "Confirme a entrega de todos os pedidos e cancelamentos antes de fechar."

  defp message(:catalog_changed),
    do: "O catálogo mudou. Remova e adicione novamente os itens para revisar preços e destinos."

  defp message(:day_closed),
    do: "Este dia operacional já foi encerrado. Selecione um dia posterior."

  defp message(:open_sessions), do: "Feche os atendimentos deste dia antes de encerrá-lo."

  defp message(:conflict),
    do: "Os dados mudaram. Revise os valores atualizados e tente novamente."

  defp message(:template_changed),
    do: "O modelo operacional foi alterado. Solicite revisão do operador."

  defp message(_), do: "Não foi possível concluir. Revise os dados e o estado do atendimento."

  defp load_picker(socket, query, page) do
    a = socket.assigns

    {products, pagination} =
      if a.can_operate && a.visit && a.visit.session.status == "open" && "items" in a.blocks do
        Operations.visit_products(a.current_scope, a.workflow_id, a.visit_id, query, page)
      else
        {[], Operations.ReadModel.empty_page()}
      end

    socket
    |> assign(
      picker_query: query,
      picker_page: pagination,
      picker_catalog: Map.new(products, &{&1.id, &1})
    )
    |> stream(:quick_products, products, reset: true)
    |> stream(:picker_products, products, reset: true)
  end

  defp working_blocks(blocks, visit) do
    setup = Enum.find_index(blocks, &(&1 == "finance_setup"))
    summary = Enum.find_index(blocks, &(&1 == "finance_summary"))

    blocks =
      if setup && summary && setup < summary,
        do: blocks |> List.delete("finance_summary") |> List.insert_at(setup, "finance_summary"),
        else: blocks

    if visit do
      service = Enum.filter(~w(items batches settlement), &(&1 in blocks))
      service ++ (blocks -- service)
    else
      blocks
    end
  end

  defp process_navigation(assigns) do
    ~H"""
    <nav
      id="process-view-navigation"
      aria-label="Visualizações do processo"
      class={["process-page-tabs", @record_view_type == "board" && "board-view-tabs"]}
    >
      <.record_presentation_navigation :if={"records" in @blocks} {assigns} />
      <.link
        :if={@overview_flow_available? || @visit}
        id="process-flow-link"
        class="btn"
        navigate={
          if @visit do
            ~p"/o/#{@current_scope.organization.slug}/processos/#{@workflow_id}/registros/#{@visit.session.ticket_id}/fluxo"
          else
            InstantflowWeb.RecordNavigation.with_context(
              ~p"/o/#{@current_scope.organization.slug}/processos/#{@workflow_id}/fluxo",
              @record_navigation
            )
          end
        }
      >Fluxo do Processo</.link>
    </nav>
    <nav
      :if={length(@pages) > 1 || @blocks != ["records"]}
      id="process-pages"
      aria-label="Páginas do processo"
      class="process-page-tabs"
    >
      <.link
        :for={page <- @pages}
        id={"process-page-#{page["key"]}"}
        patch={page_path(@current_scope, @workflow_id, page["key"], @visit_id)}
        aria-current={if page["key"] == @page_key, do: "page"}
        class="btn"
      >{page["label"]}</.link>
    </nav>
    """
  end

  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      navigation={@workspace_navigation}
      unsaved={map_size(@cart) > 0}
    >
      <div
        :if={!@visit}
        class={["page-heading", @record_view_type == "board" && "board-page-heading"]}
      >
        <div>
          <p :if={@record_view_type != "board" && @blocks != ["records"]} class="eyebrow">
            PROCESSO DA ORGANIZAÇÃO
          </p><h1>
            {@process_name}
          </h1><p>
            {@process_description}
          </p>
        </div>
      </div>
      <InstantflowWeb.CaseCreation.recovery
        :if={@workflow_id && !@visit}
        actor={@current_scope}
        source={{:process, @workflow_id}}
        event="record-create"
      />
      <.process_navigation :if={!@visit} {assigns} />
      <p
        :if={!@authorized && Enum.any?(@blocks, &(&1 in Workspaces.operational_blocks()))}
        id="operations-denied"
      >
        Seu perfil não tem acesso aos blocos operacionais deste processo.
      </p>
      <div id="operations-workspace">
        <p :if={@visit && !@current_workspace?} id="pinned-session-rules" role="status">
          Este atendimento usa as regras publicadas na abertura.
          <.link navigate={~p"/o/#{@current_scope.organization.slug}/processos/#{@workflow_id}"}>
            Abra o processo atual para novos atendimentos e configurações.
          </.link>
        </p>
        <p :if={@operational_archived?} id="archived-operations" role="status">
          Atendimento histórico arquivado. Os dados foram preservados e não aceitam novas alterações.
        </p>
        <div id="operations-print-hook" phx-hook="OperationsPrint" phx-update="ignore"></div>
        <div id="operations-connection" phx-hook="Collaboration" phx-update="ignore"></div>
        <p :if={@visit_id && !@visit} id="visit-not-found">Atendimento indisponível.</p>
        <section :if={@visit} id="active-visit" class="card template-section">
          <div
            id={"order-draft-#{OrderDraft.scope_key(@current_scope, @visit) |> String.replace("/", "-")}"}
            phx-hook="OrderDraft"
            phx-update="ignore"
            role="status"
            data-scope={OrderDraft.scope_key(@current_scope, @visit)}
          >
          </div>
          <p class="visit-context">{@process_name} · Atendimento #{@visit.session.id}</p>
          <h1>{@visit.session.resource_name}</h1>
          <p>
            {@labels["actor"]}: {Operations.actor_name(@visit.session)} · Dia operacional: {Calendar.strftime(
              @visit.session.business_date,
              "%d/%m/%Y"
            )}
          </p>
          <details id="visit-navigation" phx-mounted={JS.ignore_attributes("open")}>
            <summary>Navegar no processo</summary>
            <.process_navigation {assigns} />
            <.link navigate={
              ~p"/o/#{@current_scope.organization.slug}/processos/#{@workflow_id}/registros/#{@visit.session.ticket_id}"
            }>Histórico do fluxo</.link>
          </details>
          <p :if={@visit.session.status == "archived"} id="visit-archived">
            Atendimento arquivado sem quitação. O valor histórico foi preservado; o recurso está disponível para um novo atendimento.
          </p>
          <p :if={@visit.session.status == "settled"} id="visit-settled">
            Conta encerrada. O recurso está disponível para um novo atendimento.
          </p>
        </section>
        <section
          :if={@order_review && @can_operate && @visit}
          id="order-draft-review"
          class="card template-section"
          aria-labelledby="order-draft-title"
        >
          <h3 id="order-draft-title" tabindex="-1" phx-mounted={JS.focus()}>
            Revisar lote recuperado
          </h3>
          <p>
            {@order_review.preview.resource} · Atendimento #{@visit_id} · {@order_review.responsible}
          </p>
          <p :if={@order_review.preview.changed?} role="status">
            O catálogo mudou. Confira os preços e destinos atuais.
          </p>
          <p :if={@order_review.preview.removed > 0}>
            {@order_review.preview.removed} item(ns) indisponível(is) removido(s).
          </p>
          <ul>
            <li :for={{_, item} <- Enum.sort(@order_review.preview.cart)}>
              {item.quantity} × {item.name} · {Operations.money(item.unit_price)} por unidade · {item.destination}
              <span :if={item.notes != ""}> · {item.notes}</span>
            </li>
          </ul>
          <button
            :if={map_size(@order_review.preview.cart) > 0}
            id="restore-order-draft"
            type="button"
            class="btn primary"
            phx-click="restore-order-draft"
          >Restaurar lote para edição</button>
          <button id="discard-order-draft" type="button" class="btn" phx-click="discard-order-draft">Descartar rascunho</button>
        </section>
        <%= for block <- working_blocks(@blocks, @visit) do %>
          <%= case block do %>
            <% "records" -> %>
              <.records_block {assigns} />
            <% "catalog" -> %>
              <.catalog_block :if={@authorized && @can_configure} {assigns} />
            <% "resources" -> %>
              <details
                :if={@authorized && @visit}
                id="visit-resources"
                class="visit-disclosure"
                phx-mounted={JS.ignore_attributes("open")}
              >
                <summary>{@labels["resources"]}</summary>
                <.resources_block {assigns} />
              </details>
              <.resources_block :if={@authorized && !@visit} {assigns} />
            <% "items" -> %>
              <.items_block :if={@authorized && @can_operate && @visit} {assigns} />
            <% "batches" -> %>
              <.batches_block :if={@authorized && @visit} {assigns} />
            <% "settlement" -> %>
              <.settlement_block :if={@authorized && @visit} {assigns} />
            <% "daily_summary" -> %>
              <details
                :if={@authorized && @visit}
                id="visit-report"
                class="visit-disclosure"
                phx-mounted={JS.ignore_attributes("open")}
              >
                <summary>Resumo do dia</summary>
                <.daily_summary_block {assigns} />
              </details>
              <.daily_summary_block :if={@authorized && !@visit} {assigns} />
            <% "finance_setup" -> %>
              <.finance_setup_block {assigns} />
            <% "finance_summary" -> %>
              <.finance_summary_block {assigns} />
          <% end %>
        <% end %>
        <.print_block {assigns} />
      </div>
    </Layouts.app>
    """
  end
end
