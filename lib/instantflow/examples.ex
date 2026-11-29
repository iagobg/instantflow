defmodule Instantflow.Examples do
  @moduledoc "Optional example data installation through the supported catalog; never selected by the runtime."
  @examples ~w(enrollment incident requisition field_trip simple_approval resource_service)

  def definition(key) when key in @examples, do: read_definition("priv/workflows/#{key}.json")

  # Only the unmodified, previously shipped school incident and its local mappings
  # may be advanced automatically. Organizations can edit copies independently.
  def upgradeable?(
        "incident",
        %{definition: %{"template_version" => "1.0.0"} = old, bindings: bindings},
        next_bindings
      ) do
    old_bindings = update_in(next_bindings, ["roles"], &Map.delete(&1, "recipient"))
    bindings == old_bindings and old == read_definition("priv/workflow_upgrades/incident_v1.json")
  end

  def upgradeable?(_, _, _), do: false

  def install(actor, key, bindings),
    do: Instantflow.WorkflowCatalog.publish(actor, definition(key), bindings)

  defp read_definition(path) do
    Application.app_dir(:instantflow, path) |> File.read!() |> Jason.decode!()
  end
end
