defmodule Instantflow.WorkflowCatalog.HandoffAuthoring do
  @moduledoc """
  Authors a correction and its return as a single draft change. The participant
  page releases whole sections because runtime read and edit grants apply to sections.
  """
  alias Instantflow.WorkflowCatalog.{
    CalculationContract,
    CorrectionHandoffs,
    Definition,
    Interface,
    ParticipantPages
  }

  def defaults(d) do
    reviewer = find(d["role_requirements"], "reviewer") || List.first(d["role_requirements"])

    %{
      "review" => Enum.find_value(d["stages"], &(!&1["terminal"] && &1["key"])),
      "correction" => "",
      "staff_role" => reviewer && reviewer["key"],
      "department" => d["assignment"]["department_binding"],
      "family_role" => "",
      "relationship" => unique_key(d["participants"] || [], "responsavel"),
      "visible_sections" => [],
      "editable_sections" => []
    }
  end

  def settings(d, key) do
    with %{"handoff" => handoff, "actors" => [staff]} = edge <- find(d["transitions"], key),
         %{"scope" => "workflow_department"} <- staff,
         %{"participant" => %{"audience" => [family]} = spec} <-
           ParticipantPages.find(d, handoff["page"]),
         %{"relationship" => relationship, "scope" => "participant"} <- family,
         true <-
           relationship == handoff["relationship"] and spec["actions"] == [handoff["resubmit"]],
         true <-
           spec["visibility_roles"] == [family["role"]] and spec["status"] and !spec["history"],
         true <- (spec["messages"] || []) == [],
         true <- dedicated?(d, handoff) do
      access =
        for s <- d["sections"],
            a <- s["access"],
            actor?(a, family),
            do: {s["key"], a}

      visible = Enum.map(access, &elem(&1, 0))
      sections = Enum.filter(d["sections"], &(&1["key"] in visible))
      refs = released_refs(sections)

      if spec["fields"] == refs["fields"] and spec["documents"] == refs["documents"] and
           Enum.all?(access, fn {_key, a} ->
             a["read"] and a["edit_stages"] in [[], [edge["to"]]]
           end) do
        %{
          "review" => edge["from"],
          "correction" => edge["to"],
          "staff_role" => staff["role"],
          "department" => staff["department_binding"],
          "family_role" => family["role"],
          "relationship" => relationship,
          "visible_sections" => visible,
          "editable_sections" => for({key, a} <- access, edge["to"] in a["edit_stages"], do: key)
        }
      end
    else
      _ -> nil
    end
  end

  defp dedicated?(d, handoff) do
    Enum.count(d["transitions"], &(get_in(&1, ["handoff", "page"]) == handoff["page"])) == 1 and
      Enum.all?(ParticipantPages.pages(d), fn page ->
        page["key"] == handoff["page"] or
          Enum.all?(
            page["participant"]["audience"],
            &(&1["relationship"] != handoff["relationship"])
          )
      end)
  end

  def change(d, params, key \\ nil) when is_map(params) do
    with {:ok, d, edge} <- prepare(d, params, key),
         {:ok, d} <- share_sections(d, edge, params),
         :ok <- Definition.validate_draft(d) do
      {:ok, d}
    else
      {:error, [error | _]} -> {:error, error}
      error -> error
    end
  end

  defp prepare(d, p, nil) do
    stages = Enum.reject(d["stages"], & &1["terminal"])
    roles = d["role_requirements"]
    department = p["department"]
    family_role = p["family_role"]
    participants = d["participants"] || []

    cond do
      !find(stages, p["review"]) ->
        {:error, "Selecione uma etapa de revisão em andamento."}

      p["correction"] not in [nil, ""] and
          (!find(stages, p["correction"]) or p["correction"] == p["review"]) ->
        {:error, "Selecione uma etapa de correção diferente da revisão."}

      p["correction"] not in [nil, ""] and
          !CorrectionHandoffs.dedicated_stage?(d, p["correction"]) ->
        {:error,
         "Crie uma etapa de correção ou selecione uma etapa exclusiva, sem outras entradas ou saídas."}

      !find(roles, p["staff_role"]) or
          !Enum.any?(d["bindings"], &(&1["key"] == department and &1["type"] == "department")) ->
        {:error, "Selecione o papel e o departamento da equipe revisora."}

      family_role not in [nil, ""] and
          (!find(roles, family_role) or family_role == p["staff_role"] or
             family_role in staff_roles(d)) ->
        {:error, "Escolha para a família um papel separado dos papéis da equipe."}

      !is_binary(p["relationship"]) or
          !Regex.match?(~r/^[a-z][a-z0-9_]{0,63}$/, p["relationship"]) ->
        {:error,
         "Use uma chave de vínculo de até 64 caracteres, com letras minúsculas, números e sublinhados."}

      find(participants, p["relationship"]) ->
        {:error, "Escolha uma chave de vínculo nova para esta correção."}

      true ->
        build_loop(d, p)
    end
  end

  defp prepare(d, p, key) do
    case settings(d, key) do
      nil ->
        {:error, "Esta configuração de correção precisa ser editada nas regras do processo."}

      existing ->
        locked = Map.drop(existing, ~w(visible_sections editable_sections))

        if Enum.all?(locked, fn {k, value} -> Map.get(p, k, value) == value end),
          do: {:ok, d, find(d["transitions"], key)},
          else: {:error, "A edição desta correção mantém as etapas, o vínculo e os responsáveis."}
    end
  end

  defp build_loop(d, p) do
    {d, correction} =
      ensure_item(d, "stages", p["correction"], "correcao_familiar", %{
        "label" => "Correção pela família",
        "terminal" => false,
        "initial" => false
      })

    {d, role} =
      ensure_item(d, "role_requirements", p["family_role"], "responsavel_familiar", %{
        "label" => "Família"
      })

    staff = %{
      "scope" => "workflow_department",
      "role" => p["staff_role"],
      "department_binding" => p["department"]
    }

    family = %{"scope" => "participant", "role" => role, "relationship" => p["relationship"]}
    pages = Interface.pages(d)
    page_key = unique_key(pages, "portal_familiar")
    resubmit = unique_key(d["transitions"], "reenviar_correcao")
    request = unique_key(d["transitions"], "solicitar_correcao")

    handoff = %{"relationship" => p["relationship"], "page" => page_key, "resubmit" => resubmit}

    edge =
      transition(request, "Solicitar correção", p["review"], correction, "correction", staff)
      |> Map.put("handoff", handoff)
      |> Map.put("history_visibility", "actors")

    back =
      transition(
        resubmit,
        "Reenviar para revisão",
        correction,
        p["review"],
        "resubmission",
        family
      )

    relation = %{
      "key" => p["relationship"],
      "label" => "Família responsável",
      "kind" => "external",
      "managers" => [staff],
      "candidate_roles" => [role]
    }

    page = %{
      "key" => page_key,
      "label" => "Correção pela família",
      "blocks" => ["records"],
      "participant" => %{
        "visibility_roles" => [role],
        "audience" => [family],
        "actions" => [resubmit],
        "fields" => [],
        "documents" => [],
        "status" => true,
        "history" => false
      }
    }

    interface = Map.put(d["interface"] || %{}, "pages", pages ++ [page])
    access = interface["access"] || %{}
    views = (access["view"] || d["creation"]["roles"]) ++ [p["staff_role"]]

    d =
      d
      |> Map.put(
        "interface",
        Map.put(interface, "access", Map.put(access, "view", Enum.uniq(views)))
      )
      |> Map.put("participants", (d["participants"] || []) ++ [relation])
      |> Map.update!("capabilities", &Enum.uniq(&1 ++ ["participants"]))
      |> Map.update!("transitions", &(&1 ++ [edge, back]))

    {:ok, d, edge}
  end

  defp share_sections(d, edge, params) do
    visible = selection(params["visible_sections"])
    editable = selection(params["editable_sections"])
    sections = Enum.filter(d["sections"], &(&1["key"] in visible))
    handoff = edge["handoff"]
    page = ParticipantPages.find(d, handoff["page"])
    [family] = page["participant"]["audience"]
    [staff] = edge["actors"]

    cond do
      visible == [] or length(visible) != length(sections) ->
        {:error, "Escolha pelo menos uma seção existente para a família consultar."}

      editable -- visible != [] ->
        {:error, "Cada seção editável também precisa estar visível para a família."}

      Enum.any?(sections, &(&1["fields"] == [])) or
          Enum.any?(Enum.flat_map(sections, & &1["fields"]), fn f ->
            f["type"] == "directory_reference" or
                (f["type"] == "attachment" and !f["document_policy"])
          end) ->
        {:error,
         "Escolha seções com campos de formulário ou documentos com política de acesso. Separe as referências de diretório."}

      Enum.any?(editable, &CalculationContract.computed?(d, &1)) ->
        {:error, "Seções de cálculo só podem ser consultadas pela família."}

      Enum.any?(sections, fn section ->
        Enum.any?(
          section["access"],
          &(&1["role"] == staff["role"] and &1["scope"] == "workflow_department" and
                !actor?(&1, staff))
        )
      end) ->
        {:error,
         "Uma seção já associa esse papel a outro departamento. Revise o acesso da equipe à seção."}

      true ->
        d =
          Map.update!(d, "sections", fn all ->
            Enum.map(all, fn section ->
              access = Enum.reject(section["access"], &actor?(&1, family))

              access =
                if section["key"] in visible do
                  edit_stages = if section["key"] in editable, do: [edge["to"]], else: []

                  with_staff_access(access, staff) ++
                    [Map.merge(family, %{"read" => true, "edit_stages" => edit_stages})]
                else
                  access
                end

              Map.put(section, "access", access)
            end)
          end)

        spec = Map.merge(page["participant"], released_refs(sections))

        {:ok,
         update_in(d, ["interface", "pages"], fn pages ->
           Enum.map(
             pages,
             &if(&1["key"] == page["key"], do: Map.put(&1, "participant", spec), else: &1)
           )
         end)}
    end
  end

  defp released_refs(sections) do
    fields =
      for section <- sections,
          field <- section["fields"],
          do: {section["key"] <> "." <> field["key"], field["type"]}

    %{
      "fields" => for({ref, type} <- fields, type != "attachment", do: ref),
      "documents" => for({ref, "attachment"} <- fields, do: ref)
    }
  end

  defp with_staff_access(access, staff) do
    if Enum.any?(access, &actor?(&1, staff)),
      do: Enum.map(access, &if(actor?(&1, staff), do: Map.put(&1, "read", true), else: &1)),
      else: access ++ [Map.merge(staff, %{"read" => true, "edit_stages" => []})]
  end

  defp transition(key, label, from, to, kind, actor),
    do: %{
      "key" => key,
      "label" => label,
      "from" => from,
      "to" => to,
      "kind" => kind,
      "actors" => [actor],
      "required_fields" => [],
      "actions" => [],
      "require_reason" => kind == "correction"
    }

  defp ensure_item(d, collection, selected, prefix, attrs) when selected in [nil, ""] do
    key = unique_key(d[collection], prefix)
    {Map.update!(d, collection, &(&1 ++ [Map.put(attrs, "key", key)])), key}
  end

  defp ensure_item(d, _, selected, _, _), do: {d, selected}

  defp staff_roles(d),
    do: d["creation"]["roles"] ++ (get_in(d, ["interface", "access", "view"]) || [])

  defp actor?(rule, actor), do: Map.take(rule, Map.keys(actor)) == actor
  defp find(items, key), do: Enum.find(items, &(&1["key"] == key))
  defp selection(nil), do: []
  defp selection(list) when is_list(list), do: Enum.uniq(Enum.reject(list, &(&1 == "")))
  defp selection(_), do: [:invalid]

  defp unique_key(items, prefix) do
    if find(items, prefix) do
      Stream.iterate(2, &(&1 + 1))
      |> Enum.find_value(fn n ->
        key = "#{prefix}_#{n}"
        if !find(items, key), do: key
      end)
    else
      prefix
    end
  end
end
