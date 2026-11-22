defmodule InstantflowWeb.CalendarBuilderLiveTest do
  use InstantflowWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Instantflow.IdentityFixtures
  alias Instantflow.WorkflowCatalog.{Authoring, Templates}

  test "a blank form offers compatible event dates and saves the school calendar columns in order",
       %{conn: conn} do
    admin = staff_fixture()
    {:ok, draft} = Templates.new(admin, nil, "Passeios da turma", "form")
    {:ok, editor, _} = live(login(conn, admin), ~p"/o/horizonte/modelos/#{draft.id}")

    editor |> element("#new-calendar") |> render_click()
    assert has_element?(editor, "#calendar-date-needed")
    assert has_element?(editor, "#item_calendar_field[required]")
    refute has_element?(editor, "#item_calendar_field option[value='request.summary']")

    for {key, label, type} <- [
          {"date", "Data do passeio", "date"},
          {"destination", "Destino", "short_text"}
        ] do
      editor
      |> form("#authoring-picker", picker: %{collection: "fields", section: "request"})
      |> render_submit()

      editor
      |> form("#template-item-form", item: %{key: key, label: label, type: type})
      |> render_submit()
    end

    editor |> element("#new-calendar") |> render_click()
    assert has_element?(editor, "#item_calendar_field option[value='request.date'][selected]")

    assert has_element?(
             editor,
             "#item_columns option:first-child[value='request.date'][selected]"
           )

    editor
    |> form("#template-item-form",
      item: %{
        key: "passeios",
        label: "Calendário de passeios",
        columns: ["request.date", "stage", "request.destination"]
      }
    )
    |> render_submit()

    {:ok, saved} = Templates.get(admin, draft.id)
    calendar = Enum.find(saved.definition["views"], &(&1["key"] == "passeios"))
    assert calendar["type"] == "calendar"
    assert calendar["calendar_field"] == "request.date"
    assert calendar["columns"] == ["request.date", "stage", "request.destination"]
  end

  test "a saved school calendar retains its inferred date, metadata and column order when renamed",
       %{conn: conn} do
    admin = staff_fixture()
    {:ok, draft} = Templates.new(admin, nil, "Passeios", "field_trip")
    {:ok, editor, _} = live(login(conn, admin), ~p"/o/horizonte/modelos/#{draft.id}")
    calendar = Enum.find(draft.definition["views"], &(&1["type"] == "calendar"))
    editor |> element("#edit-views-root-calendar") |> render_click()
    refute has_element?(editor, "#item_calendar_field[required]")

    assert has_element?(
             editor,
             "#item_columns option:first-child[value='request.date'][selected]"
           )

    editor |> form("#template-item-form", item: %{label: "Agenda"}) |> render_submit()
    {:ok, saved} = Templates.get(admin, draft.id)
    assert Map.put(calendar, "label", "Agenda") in saved.definition["views"]
  end

  test "column moves preserve unsaved view settings until a single save", %{conn: conn} do
    admin = staff_fixture()
    {:ok, draft} = Templates.new(admin, nil, "Passeios", "field_trip")
    {:ok, editor, _} = live(login(conn, admin), ~p"/o/horizonte/modelos/#{draft.id}")

    editor |> element("#new-calendar") |> render_click()

    editor
    |> form("#template-item-form",
      item: %{
        key: "agenda",
        label: "Agenda",
        columns: ["request.date", "stage", "request.destination"],
        view_filters: ["request.destination"]
      }
    )
    |> render_change()

    editor |> element("[id='view-column-up-request.destination']") |> render_click()
    editor |> element("[id='view-column-up-request.destination']") |> render_click()

    assert has_element?(
             editor,
             "#view-column-order li:first-child [id='view-column-up-request.destination'][disabled]"
           )

    assert has_element?(
             editor,
             "#view-column-order li:last-child #view-column-down-stage[disabled]"
           )

    assert has_element?(
             editor,
             "#item_view_filters option[value='request.destination'][selected]"
           )

    # The next form change sends the selected options in their DOM order,
    # as the browser does on automatic form recovery.
    editor |> form("#template-item-form", item: %{label: "Agenda de passeios"}) |> render_change()

    assert has_element?(
             editor,
             "#item_columns option:first-child[value='request.destination'][selected]"
           )

    assert has_element?(editor, "#pending-form-item")
    {:ok, unchanged} = Templates.get(admin, draft.id)
    assert unchanged.revision == draft.revision
    editor |> form("#template-item-form") |> render_submit()
    {:ok, saved} = Templates.get(admin, draft.id)
    agenda = Enum.find(saved.definition["views"], &(&1["key"] == "agenda"))
    assert agenda["columns"] == ["request.destination", "request.date", "stage"]
    assert agenda["calendar_field"] == "request.date"
    assert agenda["label"] == "Agenda de passeios"
    assert agenda["filters"] == ["request.destination"]
  end

  test "reordering alone keeps saved table settings and can be discarded", %{conn: conn} do
    admin = staff_fixture()
    {:ok, draft} = Templates.new(admin, nil, "Passeios", "field_trip")
    {:ok, editor, _} = live(login(conn, admin), ~p"/o/horizonte/modelos/#{draft.id}")

    editor |> element("#edit-views-root-table") |> render_click()
    editor |> element("#view-column-down-stage") |> render_click()

    assert has_element?(
             editor,
             "#view-column-order li:first-child[id='view-column-request.summary']"
           )

    assert has_element?(editor, "#item_key[value=table]")
    assert has_element?(editor, "#pending-form-item")
    editor |> element("#discard-form-item") |> render_click()
    assert has_element?(editor, "#view-column-order li:first-child[id='view-column-stage']")
    refute has_element?(editor, "#pending-form-item")

    render_click(editor, "move-view-column", %{"column" => "stage", "direction" => "up"})
    refute has_element?(editor, "#pending-form-item")
    editor |> element("#view-column-down-stage") |> render_click()
    editor |> form("#template-item-form") |> render_submit()
    {:ok, saved} = Templates.get(admin, draft.id)
    table = Enum.find(draft.definition["views"], &(&1["key"] == "table"))

    assert Map.put(table, "columns", ["request.summary", "stage", "request.amount"]) in saved.definition[
             "views"
           ]
  end

  test "new calendars reject absent or incompatible dates and accept a date-time" do
    model = Templates.starter("trips", "Passeios")

    {:ok, model} =
      Authoring.change(model, "fields", "request", nil, %{
        "key" => "departure",
        "label" => "Saída",
        "type" => "datetime"
      })

    view = %{"key" => "agenda", "label" => "Agenda", "type" => "calendar", "columns" => ["stage"]}

    for ref <- ["", "request.missing", "request.summary"] do
      assert {:error, {:invalid_definition, [_reason]}} =
               Authoring.change(model, "views", nil, nil, Map.put(view, "calendar_field", ref))
    end

    assert {:ok, _} =
             Authoring.change(
               model,
               "views",
               nil,
               nil,
               Map.put(view, "calendar_field", "request.departure")
             )
  end
end
