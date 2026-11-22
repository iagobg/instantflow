// Install before the first channel join. Static LiveViews can already display
// command buttons when the initial connection fails.
export function guardWorkspaceCommands(liveSocket) {
  const guard = event => {
    if (document.documentElement.dataset.connection === "online" && liveSocket.isConnected()) return
    if (!event.target.closest(".app-shell")) return
    const click = event.target.closest("[phx-click]")?.getAttribute("phx-click")
    const serverClick = click && (!click.startsWith("[") || JSON.parse(click).some(([op]) => op === "push"))
    if ((event.type === "submit" && event.target.matches("[phx-submit]")) ||
        (event.type === "click" && (serverClick || event.target.closest("[data-authoritative]")))) {
      event.preventDefault()
      event.stopImmediatePropagation()
    }
  }
  document.addEventListener("submit", guard, true)
  document.addEventListener("click", guard, true)
}

export const WorkspaceConnection = {
  mounted() {
    this.workspace = this.el.closest(".app-shell")
    this.generation = 0
    this.setState = state => {
      document.documentElement.dataset.connection = state
    }
    this.setState("online")
  },
  disconnected() {
    this.generation++
    this.setState("offline")
    this.workspace.querySelectorAll('button[phx-click]:not([phx-click^="["]), form[phx-submit] button:not([type="button"])').forEach(control => {
      if (!control.hasAttribute("aria-disabled")) {
        control.setAttribute("aria-disabled", "true")
        control.dataset.connectionPaused = ""
      }
    })
    this.workspace.querySelectorAll("[data-authoritative]").forEach(control => {
      control.disabled = true
    })
  },
  reconnected() {
    const generation = ++this.generation
    this.setState("checking")
    const enable = () => {
      if (generation !== this.generation) return
      this.workspace.querySelectorAll("[data-authoritative]").forEach(control => {
        control.disabled = control.dataset.blocked === "true"
      })
      this.workspace.querySelectorAll("[data-connection-paused]").forEach(control => {
        control.removeAttribute("aria-disabled")
        delete control.dataset.connectionPaused
      })
      this.setState("online")
    }
    // The join already loaded a fresh authorized view. Case and record workspaces
    // also reconcile their recovered forms before enabling another command.
    if (this.workspace.querySelector('[phx-hook="Collaboration"]')) {
      this.pushEvent("reconcile", {}, enable)
    } else {
      enable()
    }
  },
  destroyed() {
    this.generation++
    if (!document.getElementById(this.el.id) || document.getElementById(this.el.id) === this.el) {
      delete document.documentElement.dataset.connection
    }
  },
}

export const Collaboration = {
  mounted() {
    this.timer = setInterval(() => {
      if (document.documentElement.dataset.connection === "online") {
        this.pushEvent("heartbeat", {})
      }
    }, 15000)
  },
  destroyed() {
    clearInterval(this.timer)
  },
}
