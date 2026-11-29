defmodule InstantflowWeb.ConfiguredViewsLiveTest do
  use InstantflowWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Instantflow.IdentityFixtures
  import Instantflow.WorkflowFixtures
  alias Instantflow.{Repo, WorkflowCatalog.Templates}

  test "offered short-text choices survive opening a record and returning to the filtered list",
       %{conn: conn} do
    f = workflow_fixture()

    definition =
      f.definition
      |> put_in(["sections", Access.at(0), "access"], [
        %{
          "role" => "requester",
          "scope" => "requester",
          "read" => true,
          "edit_stages" => ["draft"]
        }
      ])
      |> put_in(["views", Access.at(0), "filters"], ["request.summary"])

    {:ok, version} =
      Instantflow.WorkflowCatalog.publish(f.admin, definition, f.bindings, f.version.number)

    f = %{f | version: version}
    choices = [String.duplicate("á", 51), String.duplicate("a", 200), String.duplicate("界", 200)]

    cases =
      for value <- choices do
        id = create_ticket(f)
        assert {:ok, _} = save(f.requester, id, Map.put(values(), "summary", value))
        {value, id}
      end

    hidden = create_ticket(%{f | requester: f.reviewer})
    private_value = String.duplicate("特", 200)

    assert {:ok, _} =
             save(
               f.reviewer,
               hidden,
               Map.put(values(), "summary", private_value)
             )

    assert Instantflow.WorkflowCatalog.Views.search(
             f.requester,
             version.workflow_id,
             "requests",
             %{
               "fields" => %{
                 "request.summary" =>
                   Instantflow.WorkflowRuntime.FilterValue.for_navigation(private_value)
               }
             }
           ).rows == []

    conn = login(conn, f.requester)

    for {value, id} <- cases do
      assert [%{id: ^id}] =
               Instantflow.WorkflowCatalog.Views.search(
                 f.requester,
                 version.workflow_id,
                 "requests",
                 %{"fields" => %{"request.summary" => value}}
               ).rows

      {:ok, list, _} = live(conn, ~p"/o/horizonte/processos/#{version.workflow_id}")
      list |> element("#record_presentations-requests") |> render_click()
      select = "[id='record-filter-request.summary']"
      assert has_element?(list, select <> " option[value='#{value}']")
      refute has_element?(list, select <> " option", private_value)

      list
      |> form("#process-record-filters", record_filter: %{fields: %{"request.summary" => value}})
      |> render_submit()

      assert has_element?(list, "#open-process-record-#{id}")

      {:ok, detail, _} =
        list |> element("#open-process-record-#{id}") |> render_click() |> follow_redirect(conn)

      {:ok, restored, _} =
        detail |> element("#record-back-process") |> render_click() |> follow_redirect(conn)

      assert has_element?(restored, select <> " option[value='#{value}'][selected]")
      assert has_element?(restored, "#open-process-record-#{id}")

      for {_, other} <- cases,
          other != id,
          do: refute(has_element?(restored, "#open-process-record-#{other}"))

      refute has_element?(restored, "#open-process-record-#{hidden}")
    end
  end

  test "all ten Unicode field selections fit in a bookmark and resolve to the original choices" do
    fields =
      for i <- 1..10, into: %{} do
        key =
          String.pad_leading(Integer.to_string(i), 64, "s") <> "." <> String.duplicate("f", 64)

        {key, String.duplicate("界", 199) <> Integer.to_string(rem(i, 10))}
      end

    context = %{"filters" => %{"fields" => fields}}
    link = InstantflowWeb.RecordNavigation.with_context("/processos/1", context)
    assert byte_size(link) < 8192

    restored =
      Plug.Conn.Query.decode(URI.parse(link).query)["context"]
      |> InstantflowWeb.RecordNavigation.context()

    assert map_size(restored["filters"]["fields"]) == 10

    for {ref, value} <- fields do
      assert Instantflow.WorkflowRuntime.FilterValue.selected(
               restored["filters"]["fields"][ref],
               Map.values(fields)
             ) == value
    end
  end

  test "typed view authoring publishes bounded filters and generated pages operate them", %{
    conn: conn
  } do
    f = workflow_fixture()
    {:ok, draft} = Templates.clone(f.admin, f.version.id)
    {:ok, editor, _} = live(login(conn, f.admin), ~p"/o/horizonte/modelos/#{draft.id}")
    editor |> form("#authoring-picker", picker: %{collection: "views"}) |> render_submit()

    editor
    |> form("#template-item-form",
      item: %{
        key: "scoped",
        label: "Fila configurada",
        type: "board",
        columns: ["stage", "request.summary"],
        view_filters: ["request.summary"],
        visibility_roles: ["requester", "reviewer"],
        sort_field: "request.summary",
        sort_direction: "asc"
      }
    )
    |> render_submit()

    refute has_element?(editor, "#publish-template[disabled]")
    editor |> element("#publish-template") |> render_click()
    editor |> element("#confirm-publish-template") |> render_click()
    {:ok, published} = Templates.get(f.admin, draft.id)
    version = Repo.get!(Instantflow.WorkflowCatalog.Version, published.published_version_id)
    f = %{f | version: version}
    a = create_ticket(f)
    b = create_ticket(f)
    assert {:ok, _} = save(f.requester, a, Map.put(values(), "summary", "Alfa"))
    assert {:ok, _} = save(f.requester, b, Map.put(values(), "summary", "Zeta"))

    {:ok, process, _} =
      live(
        login(Phoenix.ConnTest.build_conn(), f.requester),
        ~p"/o/horizonte/processos/#{version.workflow_id}"
      )

    process
    |> element("#record_presentations-scoped")
    |> render_click()

    assert has_element?(process, "[id='record-filter-request.summary'] option[value='Alfa']")

    process
    |> form("#process-record-filters",
      record_filter: %{fields: %{"request.summary" => "Alfa"}}
    )
    |> render_submit()

    assert has_element?(process, "#open-process-record-#{a}")
    refute has_element?(process, "#open-process-record-#{b}")
  end
end
