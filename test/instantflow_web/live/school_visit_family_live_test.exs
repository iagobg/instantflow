defmodule InstantflowWeb.SchoolVisitFamilyLiveTest do
  use InstantflowWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import Instantflow.IdentityFixtures
  alias Instantflow.{BuilderFixtures, Participants, WorkflowRuntime}
  alias Instantflow.Demo.Scenario
  alias Instantflow.WorkflowCatalog.{Definition, Interchange}

  test "each guardian can decide on only their own student’s participation" do
    {:ok, definition} =
      File.read!(Path.expand("../../../scripts/fixtures/autorizacao-individual.json", __DIR__))
      |> Interchange.decode()

    assert :ok == Definition.validate(definition)
    admin = staff_fixture()
    coordinator = staff_fixture("staff")

    version =
      BuilderFixtures.install(admin, definition, %{
        "roles" => %{"coordenacao" => ["staff"], "responsavel" => ["external"]},
        "departments" => %{"equipe" => coordinator.department_id}
      })

    families =
      for {email, student} <- [{"luciana", "Rafael Martins"}, {"marcos", "Helena Duarte"}] do
        family = BuilderFixtures.invite_external(admin, email <> "@example.test")

        {:ok, %{"ticket_id" => id}} =
          WorkflowRuntime.command(coordinator, %{
            "operation" => "create",
            "workflow_id" => version.workflow_id,
            "key" => Ecto.UUID.generate()
          })

        Scenario.save!(
          coordinator,
          id,
          "convite",
          %{
            "estudante" => student,
            "data" => "2026-12-09",
            "destino" => "Museu de História",
            "orientacoes" => "Saída às 8h e retorno às 12h."
          },
          Ecto.UUID.generate()
        )

        Scenario.save!(coordinator, id, "controle", %{"registro" => 31}, Ecto.UUID.generate())
        Scenario.transition!(coordinator, id, "abrir", Ecto.UUID.generate())

        cmd = fn operation, revision ->
          BuilderFixtures.participant_command(id, family.id, operation, revision)
          |> Map.put("relationship", "familia")
        end

        base = "/o/horizonte/processos/#{version.workflow_id}/participacao/familia"
        path = "#{base}/registros/#{id}"
        {:ok, _} = Participants.command(coordinator, cmd.("create", 0))

        assert {:error, {:redirect, %{to: "/o/horizonte/processos"}}} =
                 live(login(Phoenix.ConnTest.build_conn(), family), path)

        {:ok, _} = Participants.command(coordinator, cmd.("verify", 1))
        %{family: family, id: id, base: base, path: path, student: student}
      end

    [a, b] = families

    for {own, other, edge, expected} <- [
          {a, b, "autorizar", "Participação autorizada"},
          {b, a, "recusar", "Participação não autorizada"}
        ] do
      session = login(Phoenix.ConnTest.build_conn(), own.family)
      {:ok, list, _} = live(session, own.base)
      assert has_element?(list, "#participant-open-#{own.id}")
      refute has_element?(list, "#participant-open-#{other.id}")
      assert {:error, {:redirect, %{to: "/o/horizonte/processos"}}} = live(session, other.path)
      {:ok, portal, _} = live(session, own.path)
      assert has_element?(portal, "#participant-record", own.student)
      assert has_element?(portal, "#participant-record", "Museu de História")
      refute has_element?(portal, "#participant-record", other.student)
      refute has_element?(portal, "#participant-record", "Número da solicitação")
      refute has_element?(portal, "#participant-history p")
      assert has_element?(portal, "#participant-action-autorizar")
      assert has_element?(portal, "#participant-action-recusar")

      assert {:error, _reason} =
               Instantflow.WorkflowFixtures.transition(coordinator, own.id, edge)

      portal |> element("form:has(#participant-action-#{edge})") |> render_submit()
      assert has_element?(portal, "#participant-status", expected)
      refute has_element?(portal, "#participant-action-autorizar")
      assert {:ok, data} = WorkflowRuntime.get(coordinator, own.id)
      assert data.ticket.stage == if(edge == "autorizar", do: "autorizada", else: "recusada")
    end
  end
end
