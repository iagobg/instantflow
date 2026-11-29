defmodule InstantflowWeb.WorkflowGraphComponents do
  use InstantflowWeb, :html

  @doc "Describe connections from the definition already projected for this viewer."
  def inspection(definition, focus) do
    stages = Map.new(definition["stages"], &{&1["key"], &1})

    if stage = stages[focus] do
      connections =
        for edge <- definition["transitions"],
            focus in [edge["from"], edge["to"]],
            other = stages[if(edge["from"] == focus, do: edge["to"], else: edge["from"])] do
          %{
            id: edge["key"],
            label: edge["label"],
            other: other["key"],
            other_label: other["label"],
            direction: if(edge["from"] == focus, do: "Destino", else: "Origem")
          }
        end

      {%{
         label: stage["label"],
         initial?: stage["initial"],
         terminal?: stage["terminal"],
         connected?: connections != []
       }, connections}
    else
      {nil, []}
    end
  end

  attr :graph_width, :integer, required: true
  attr :graph_height, :integer, required: true
  attr :streams, :map, required: true
  attr :inspected_stage, :map, default: nil
  attr :current_stage, :string, default: nil

  def workflow_graph(assigns) do
    ~H"""
    <div class="graph-frame">
      <div class={["graph-workspace", @inspected_stage && "has-inspection"]}>
        <div class="graph-map">
          <div
            id="graph-focus-controller"
            class="graph-controls"
            phx-hook="WorkflowGraph"
            phx-update="ignore"
          >
            <div class="graph-mode-switch" role="group" aria-label="Visualização do fluxo">
              <button id="graph-view-map" type="button" aria-controls="workflow-graph-viewport">Mapa</button>
              <button id="graph-view-stages" type="button" aria-controls="graph-stage-trail">Etapas</button>
            </div>
            <div class="graph-scale-controls" role="group" aria-label="Escala do diagrama">
              <button id="graph-fit" type="button" class="btn" aria-controls="workflow-graph-viewport">
                Ajustar à tela
              </button>
              <button
                id="graph-zoom-out"
                type="button"
                class="btn graph-zoom-button"
                aria-label="Diminuir zoom"
                aria-controls="workflow-graph-viewport"
              >
                −
              </button>
              <output id="graph-zoom-level" aria-label="Zoom do diagrama">Automático</output>
              <button
                id="graph-zoom-in"
                type="button"
                class="btn graph-zoom-button"
                aria-label="Aumentar zoom"
                aria-controls="workflow-graph-viewport"
              >
                +
              </button>
            </div>
          </div>
          <div
            id="workflow-graph-viewport"
            class="workflow-graph"
            tabindex="0"
            role="region"
            aria-label="Mapa de etapas"
            aria-describedby="graph-keyboard-help"
          >
            <svg
              id="workflow-graph"
              viewBox={"0 0 #{@graph_width} #{@graph_height}"}
              role="group"
              aria-labelledby="workflow-graph-title"
            >
              <title id="workflow-graph-title">Etapas e caminhos do processo</title>
              <defs>
                <marker
                  id="workflow-arrow"
                  viewBox="0 0 10 10"
                  refX="9"
                  refY="5"
                  markerWidth="6"
                  markerHeight="6"
                  orient="auto-start-reverse"
                >
                  <path d="M 0 0 L 10 5 L 0 10 z" />
                </marker>
              </defs>
              <g id="graph-edges" phx-update="stream">
                <g
                  :for={{id, edge} <- @streams.graph_edges}
                  id={id}
                  class={[
                    "graph-connection",
                    edge.secondary? && "secondary",
                    edge.dimmed? && "dimmed"
                  ]}
                >
                  <title>{edge.title}</title>
                  <path
                    d={edge.path}
                    fill="none"
                    class="graph-edge"
                    marker-end="url(#workflow-arrow)"
                  />
                  <text
                    :if={edge.show_label?}
                    x={edge.label_x}
                    y={edge.label_y}
                    text-anchor={edge.anchor}
                    class="graph-edge-label"
                  >
                    <tspan
                      :for={{line, i} <- Enum.with_index(edge.label_lines)}
                      x={edge.label_x}
                      dy={if i == 0, do: 0, else: 14}
                    >
                      {line}
                    </tspan>
                  </text>
                </g>
              </g>
              <g id="graph-nodes" phx-update="stream">
                <g
                  :for={{id, node} <- @streams.graph_nodes}
                  id={id}
                  class={[
                    "graph-stage",
                    node.focused? && "focused",
                    node.dimmed? && "dimmed",
                    node.id == @current_stage && "current"
                  ]}
                  role="button"
                  tabindex={
                    if node.focused? || (is_nil(@inspected_stage) && node.initial),
                      do: "0",
                      else: "-1"
                  }
                  aria-label={node.label}
                  aria-pressed={to_string(node.focused?)}
                  aria-current={if node.id == @current_stage, do: "step"}
                  data-stage={node.id}
                  data-stage-tone={InstantflowWeb.StageBoardComponents.stage_tone(node.id)}
                  phx-click={JS.push("focus-stage", value: %{graph: %{stage: node.id}})}
                >
                  <title>{node.label}</title>
                  <rect
                    x={node.x}
                    y={node.y}
                    width={node.width}
                    height={node.height}
                    rx="9"
                    class="graph-node"
                  />
                  <path
                    d={"M #{node.x + 3} #{node.y + 9} v #{node.height - 18}"}
                    stroke="var(--stage-ink)"
                    stroke-width="5"
                    stroke-linecap="round"
                  />
                  <text x={node.x + 14} y={node.y + 23} class="graph-node-label">
                    <tspan
                      :for={{line, i} <- Enum.with_index(node.lines)}
                      x={node.x + 14}
                      dy={if i == 0, do: 0, else: 17}
                    >
                      {line}
                    </tspan>
                  </text>
                  <text x={node.x + 14} y={node.y + node.height - 10} class="graph-note">
                    {stage_status(node, @current_stage)}
                  </text>
                </g>
              </g>
            </svg>
          </div>
          <div id="graph-stage-trail" role="region" aria-label="Etapas para inspeção" tabindex="0">
            <ul id="graph-steps" phx-update="stream">
              <li
                :for={{id, node} <- @streams.graph_steps}
                id={id}
                data-stage={node.id}
                data-stage-tone={InstantflowWeb.StageBoardComponents.stage_tone(node.id)}
              >
                <button
                  type="button"
                  aria-pressed={to_string(node.focused?)}
                  aria-current={if @current_stage == node.id, do: "step"}
                  aria-controls="graph-inspection"
                  phx-click={JS.push("focus-stage", value: %{graph: %{stage: node.id}})}
                >
                  <strong>{node.label}</strong>
                  <small :if={
                    node.initial || node.terminal || node.id == @current_stage || node.focused?
                  }>
                    {stage_status(node, @current_stage)}
                  </small>
                </button>
              </li>
            </ul>
          </div>
          <div class="graph-legend" aria-label="Legenda das conexões">
            <span><i class="graph-swatch"></i>Avanço</span>
            <span><i class="graph-swatch secondary"></i>Correção e outros caminhos</span>
          </div>
          <p id="graph-keyboard-help" class="graph-help">
            Selecione uma etapa para ver seus caminhos. No teclado, use as setas para percorrer as etapas e Enter para inspecionar.
          </p>
        </div>
        <aside id="graph-inspection" aria-label="Detalhes da etapa" class="graph-inspection">
          <div id="graph-inspection-status" role="status">
            <%= if @inspected_stage do %>
              <h3>Etapa em inspeção</h3>
              <p><strong>{@inspected_stage.label}</strong></p>
              <p :if={@inspected_stage.initial? || @inspected_stage.terminal?} class="graph-help">
                {if @inspected_stage.initial?, do: "Etapa inicial. "}{if @inspected_stage.terminal?,
                  do: "Etapa final."}
              </p>
            <% else %>
              Visão geral · Todas as etapas visíveis
            <% end %>
          </div>
          <p :if={@inspected_stage && !@inspected_stage.connected?} class="graph-help">
            Nenhum caminho visível para esta etapa.
          </p>
          <ul id="graph-inspection-connections" phx-update="stream">
            <li :for={{id, edge} <- @streams.inspection_edges} id={id} data-transition={edge.id}>
              <strong>{edge.label}</strong>
              <span>
                {edge.direction} ·
                <button
                  type="button"
                  phx-click={JS.push("focus-stage", value: %{graph: %{stage: edge.other}})}
                >{edge.other_label}</button>
              </span>
            </li>
          </ul>
        </aside>
      </div>
    </div>
    """
  end

  defp stage_status(node, current_stage) do
    [
      node.id == current_stage && "Etapa atual",
      node.focused? && "Em inspeção",
      node.initial && "Inicial",
      node.terminal && "Final"
    ]
    |> Enum.filter(& &1)
    |> Enum.join(" · ")
  end
end
