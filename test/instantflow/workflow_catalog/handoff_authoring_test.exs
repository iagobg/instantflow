defmodule Instantflow.WorkflowCatalog.HandoffAuthoringTest do
  use ExUnit.Case, async: true

  alias Instantflow.WorkflowCatalog.{
    Authoring,
    Bindings,
    Definition,
    HandoffAuthoring,
    ParticipantPages,
    Templates
  }

  setup do
    d = Templates.starter("admissao", "Admissão escolar")
    [request] = d["sections"]
    private = Map.merge(request, %{"key" => "staff", "label" => "Parecer interno"})
    d = Map.put(d, "sections", [request, private])

    settings =
      Map.merge(HandoffAuthoring.defaults(d), %{
        "relationship" => "responsavel_legal",
        "visible_sections" => ["request"],
        "editable_sections" => ["request"]
      })

    %{definition: d, settings: settings}
  end

  test "an ordinary blank workflow can publish a dedicated verified correction loop", %{
    definition: d,
    settings: p
  } do
    assert {:ok, updated} = HandoffAuthoring.change(d, p)
    assert :ok = Definition.validate(updated)
    assert [relation] = updated["participants"]

    assert %{
             "kind" => "external",
             "key" => "responsavel_legal",
             "candidate_roles" => [family_role],
             "managers" => [staff]
           } = relation

    assert staff == %{
             "role" => "reviewer",
             "scope" => "workflow_department",
             "department_binding" => "responsible"
           }

    assert family_role not in updated["creation"]["roles"]
    assert family_role not in updated["interface"]["access"]["view"]
    assert "reviewer" in updated["interface"]["access"]["view"]
    assert [original, outbound, resubmit] = updated["transitions"]
    assert [original] == d["transitions"]

    assert %{
             "from" => "draft",
             "kind" => "correction",
             "require_reason" => true,
             "history_visibility" => "actors",
             "actors" => [^staff]
           } = outbound

    assert resubmit["from"] == outbound["to"]
    assert resubmit["to"] == outbound["from"]
    assert resubmit["kind"] == "resubmission"
    [page] = ParticipantPages.pages(updated)

    assert outbound["handoff"] == %{
             "relationship" => relation["key"],
             "resubmit" => resubmit["key"],
             "page" => page["key"]
           }

    spec = page["participant"]
    [family] = spec["audience"]

    assert family == %{
             "role" => family_role,
             "scope" => "participant",
             "relationship" => relation["key"]
           }

    assert resubmit["actors"] == [family]
    assert spec["actions"] == [resubmit["key"]]
    assert spec["fields"] == ["request.summary"]
    assert spec["status"] and !spec["history"]
    [shared, internal] = updated["sections"]

    assert Enum.any?(
             shared["access"],
             &(&1["relationship"] == relation["key"] and &1["read"] and
                 &1["edit_stages"] == [outbound["to"]])
           )

    assert internal == List.last(d["sections"])

    assert {:ok, revised} =
             Authoring.change(updated, "transitions", nil, outbound["key"], %{
               "key" => outbound["key"],
               "label" => "Devolver",
               "kind" => "correction",
               "from" => outbound["from"],
               "to" => outbound["to"],
               "require_reason" => true
             })

    assert Enum.find(revised["transitions"], &(&1["key"] == outbound["key"]))["handoff"] ==
             outbound["handoff"]
  end

  test "changing family visibility updates grants and page together without modifying the graph",
       %{definition: d, settings: p} do
    assert {:ok, original} = HandoffAuthoring.change(d, p)
    edge = Enum.find(original["transitions"], & &1["handoff"])

    assert %{"relationship" => "responsavel_legal", "visible_sections" => ["request"]} =
             existing = HandoffAuthoring.settings(original, edge["key"])

    params = Map.merge(existing, %{"visible_sections" => ["staff"], "editable_sections" => []})
    assert {:ok, revised} = HandoffAuthoring.change(original, params, edge["key"])
    assert :ok = Definition.validate(revised)
    assert revised["transitions"] == original["transitions"]
    [request, internal] = revised["sections"]
    refute Enum.any?(request["access"], &(&1["relationship"] == existing["relationship"]))

    assert Enum.any?(
             internal["access"],
             &(&1["relationship"] == existing["relationship"] and &1["edit_stages"] == [])
           )

    assert [%{"participant" => %{"fields" => ["staff.summary"]}}] =
             ParticipantPages.pages(revised)

    assert {:error, _} =
             HandoffAuthoring.change(original, Map.put(params, "review", "closed"), edge["key"])
  end

  test "preserves a manually narrowed page and disallows overlapping publication mappings", %{
    definition: d,
    settings: p
  } do
    assert {:ok, model} = HandoffAuthoring.change(d, p)
    [page] = ParticipantPages.pages(model)
    edge = Enum.find(model["transitions"], & &1["handoff"])
    narrow = put_in(page, ["participant", "fields"], [])
    narrowed = update_in(model, ["interface", "pages"], &List.replace_at(&1, -1, narrow))
    assert HandoffAuthoring.settings(narrowed, edge["key"]) == nil
    assert {:error, _} = HandoffAuthoring.change(narrowed, p, edge["key"])

    family = List.first(page["participant"]["visibility_roles"])

    mappings = %{
      "departments" => %{},
      "roles" => %{family => ["parent"], "requester" => ["admin"], "reviewer" => ["parent"]}
    }

    assert Enum.any?(
             Bindings.errors(model, mappings, 0),
             &String.starts_with?(&1, "mapeamentos.roles.#{family}:")
           )

    assert Bindings.errors(model, mappings, 0, :partial) == []
    fixed = put_in(mappings, ["roles", "reviewer"], ["admissions"])

    refute Enum.any?(
             Bindings.errors(model, fixed, 0),
             &String.starts_with?(&1, "mapeamentos.roles.")
           )
  end

  test "rejects unavailable selections and attempts to reuse unrelated authority", %{
    definition: d,
    settings: p
  } do
    for changes <- [
          %{"review" => "closed"},
          %{"correction" => "draft"},
          %{"relationship" => "a.b"},
          %{"family_role" => "requester"},
          %{"family_role" => "reviewer"},
          %{"visible_sections" => ["missing"]},
          %{"editable_sections" => ["staff"]},
          %{"department" => "typo"}
        ] do
      assert {:error, _} = HandoffAuthoring.change(d, Map.merge(p, changes))
    end

    assert {:ok, original} = HandoffAuthoring.change(d, p)
    assert {:error, _} = HandoffAuthoring.change(original, p)
    params = Map.merge(p, %{"relationship" => "segundo_responsavel", "editable_sections" => []})
    assert {:ok, multiple} = HandoffAuthoring.change(original, params)
    assert :ok = Definition.validate(multiple)
    assert length(ParticipantPages.pages(multiple)) == 2
  end
end
