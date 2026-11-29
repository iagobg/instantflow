// LiveView owns the stages and their permissions. The hook only positions the
// authorized SVG and uses each stage's existing LiveView event to inspect it.
const maxZoom = 2
const step = 1.35

export const WorkflowGraph = {
  mounted() {
    const map = this.el.closest(".graph-map")
    this.frameElement = map.closest(".graph-frame")
    this.trail = map.querySelector("#graph-stage-trail")
    this.mapButton = this.el.querySelector("#graph-view-map")
    this.stagesButton = this.el.querySelector("#graph-view-stages")
    this.viewport = map.querySelector("#workflow-graph-viewport")
    this.svg = map.querySelector("#workflow-graph")
    this.level = this.el.querySelector("#graph-zoom-level")
    this.larger = this.el.querySelector("#graph-zoom-in")
    this.smaller = this.el.querySelector("#graph-zoom-out")
    this.fit = this.el.querySelector("#graph-fit")
    this.scale = null
    this.activeStage = null
    this.onControl = event => {
      const button = event.target.closest("button")
      if (button === this.mapButton || button === this.stagesButton) {
        this.preferredMode = button === this.mapButton ? "map" : "stages"
        this.setMode()
        if (this.preferredMode === "map") this.fitAll()
      }
      if (button === this.fit) this.fitAll()
      if (button === this.larger) this.adjustZoom(step)
      if (button === this.smaller) this.adjustZoom(1 / step)
    }
    this.onKey = event => {
      const node = event.target.closest("[data-stage]")
      if (!node) return
      if (event.key === "Enter" || event.key === " ") {
        event.preventDefault()
        if (!event.repeat) node.dispatchEvent(new MouseEvent("click", {bubbles: true}))
        return
      }
      const nodes = this.nodes()
      const index = nodes.indexOf(node)
      const next = {
        ArrowDown: Math.min(index + 1, nodes.length - 1),
        ArrowRight: Math.min(index + 1, nodes.length - 1),
        ArrowUp: Math.max(0, index - 1),
        ArrowLeft: Math.max(0, index - 1),
        Home: 0, End: nodes.length - 1,
      }[event.key]
      if (next === undefined) return
      event.preventDefault()
      this.tabStop(nodes[next])
      nodes[next].focus({preventScroll: true})
      this.center(nodes[next])
    }
    this.onFocus = event => {
      const node = this.svg.contains(event.target) && event.target.closest("[data-stage]")
      this.focusedStage = node ? node.dataset.stage : null
      this.focusedStep = this.trail.contains(event.target) && event.target.closest("[data-stage]")?.dataset.stage
      if (node) this.tabStop(node)
    }
    this.onMapClick = event => {
      const node = event.target.closest("[data-stage]")
      if (node) {
        this.tabStop(node)
        node.focus({preventScroll: true})
      }
    }
    this.afterPatch = () => {
      this.setMode()
      this.measure()
      if (this.focusedStep && this.el.dataset.mode === "stages" && document.activeElement === document.body) {
        this.stepButton(this.focusedStep)?.focus({preventScroll: true})
      }
      const nodes = this.nodes()
      const restored = nodes.find(node => node.dataset.stage === this.focusedStage)
      const selected = restored || nodes.find(node => node.dataset.stage === this.activeStage) ||
        nodes.find(node => node.classList.contains("focused")) || nodes[0]
      if (selected) this.tabStop(selected)
      if (restored && this.el.dataset.mode === "map" && document.activeElement === document.body) {
        restored.focus({preventScroll: true})
      }
    }
    this.el.addEventListener("click", this.onControl)
    this.viewport.addEventListener("click", this.onMapClick)
    this.viewport.addEventListener("keydown", this.onKey)
    document.addEventListener("focusin", this.onFocus)
    this.observer = new MutationObserver(this.afterPatch)
    this.observer.observe(this.svg, {childList: true, subtree: true, attributes: true, attributeFilter: ["viewBox"]})
    this.resizer = new ResizeObserver(() => {
      this.setMode()
      this.measure()
    })
    this.resizer.observe(this.frameElement)
    this.resizer.observe(this.viewport)
    this.handleEvent("workflow-graph-focus", ({stage}) => {
      cancelAnimationFrame(this.frame)
      this.frame = requestAnimationFrame(() => {
        const node = this.nodes().find(item => item.dataset.stage === stage)
        if (!node) return this.fitAll()
        this.inspect(node)
      })
    })
    this.afterPatch()
    const initial = this.svg.querySelector(".graph-stage.focused")
    if (initial) this.frame = requestAnimationFrame(() => this.inspect(initial))
  },

  setMode() {
    const mode = this.preferredMode || (this.frameElement.clientWidth < 640 ? "stages" : "map")
    if (mode === this.el.dataset.mode) return
    this.el.dataset.mode = mode
    this.mapButton.setAttribute("aria-pressed", String(mode === "map"))
    this.stagesButton.setAttribute("aria-pressed", String(mode === "stages"))
    if (mode === "stages") this.showStep(this.svg.querySelector(".graph-stage.focused")?.dataset.stage)
  },

  stepButton(stage) {
    if (!stage) return null
    return this.trail.querySelector('[data-stage="' + CSS.escape(stage) + '"] button')
  },

  showStep(stage) {
    const button = this.stepButton(stage)
    if (button) {
      const box = button.getBoundingClientRect()
      const frame = this.trail.getBoundingClientRect()
      this.trail.scrollBy(0, box.top - frame.top - (this.trail.clientHeight - box.height) / 2)
    }
  },

  inspect(node) {
    this.tabStop(node)
    if (this.el.dataset.mode === "stages") return this.showStep(node.dataset.stage)
    this.scale = Math.max(1, this.scale || this.fitScale())
    this.measure()
    this.center(node)
  },

  nodes() { return Array.from(this.svg.querySelectorAll("#graph-nodes [data-stage]")) },

  tabStop(active) {
    this.activeStage = active.dataset.stage
    for (const node of this.nodes()) node.tabIndex = node === active ? 0 : -1
  },

  fitScale() {
    const {width, height} = this.svg.viewBox.baseVal
    return Math.min(1, this.viewport.clientWidth / width, this.viewport.clientHeight / height)
  },

  measure() {
    const {width, height} = this.svg.viewBox.baseVal
    const fit = this.fitScale()
    if (!fit || !width || !height) return
    this.zoom = Math.max(fit, this.scale || fit)
    this.svg.style.width = Math.floor(width * this.zoom) + "px"
    this.svg.style.height = Math.floor(height * this.zoom) + "px"
    const label = Math.round(100 * this.zoom) + "%"
    if (this.level.textContent !== label) this.level.textContent = label
    this.smaller.disabled = this.zoom <= fit + 0.001
    this.larger.disabled = this.zoom >= maxZoom
  },

  fitAll() {
    this.scale = null
    this.viewport.scrollTo(0, 0)
    this.measure()
  },

  adjustZoom(multiplier) {
    const viewport = this.viewport
    const old = this.svg.getBoundingClientRect()
    const frame = viewport.getBoundingClientRect()
    const x = (frame.left + viewport.clientWidth / 2 - old.left) / old.width
    const y = (frame.top + viewport.clientHeight / 2 - old.top) / old.height
    this.scale = Math.min(maxZoom, Math.max(this.fitScale(), this.zoom * multiplier))
    if (this.scale <= this.fitScale() + 0.001) return this.fitAll()
    this.measure()
    const box = this.svg.getBoundingClientRect()
    viewport.scrollBy(box.left + box.width * x - frame.left - viewport.clientWidth / 2,
      box.top + box.height * y - frame.top - viewport.clientHeight / 2)
  },

  center(node) {
    const box = node.getBoundingClientRect()
    const frame = this.viewport.getBoundingClientRect()
    this.viewport.scrollBy(box.left - frame.left + (box.width - this.viewport.clientWidth) / 2,
      box.top - frame.top + (box.height - this.viewport.clientHeight) / 2)
  },

  destroyed() {
    cancelAnimationFrame(this.frame)
    this.resizer.disconnect()
    this.observer.disconnect()
    this.el.removeEventListener("click", this.onControl)
    this.viewport.removeEventListener("click", this.onMapClick)
    this.viewport.removeEventListener("keydown", this.onKey)
    document.removeEventListener("focusin", this.onFocus)
  },
}
