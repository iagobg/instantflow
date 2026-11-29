const draftForms = 'form[phx-change="dirty"], form[phx-change="draft"]'

export const UnsavedWork = {
  mounted() {
    const listeners = new AbortController()
    const {signal} = listeners
    const pending = new Map()
    let lastField

    const dirty = () => this.el.dataset.unsaved === "true" || pending.size > 0 ||
      Array.from(this.el.querySelectorAll("#transition-form textarea")).some(field => field.value !== "")

    const resume = () => {
      if (lastField?.isConnected && lastField.getClientRects().length) lastField.focus()
    }

    const beforeUnload = event => {
      if (!dirty()) return
      resume()
      event.preventDefault()
      event.returnValue = true
    }

    this.syncGuard = () => {
      for (const form of pending.keys()) if (!form.isConnected) pending.delete(form)
      if (dirty()) window.addEventListener("beforeunload", beforeUnload)
      else window.removeEventListener("beforeunload", beforeUnload)
    }

    // Protect the first keystroke, including while its LiveView change is in flight.
    this.el.addEventListener("input", event => {
      const target = event.target
      const form = target.form
      if (form?.matches(draftForms)) pending.set(form, event)
      else if (form?.id !== "transition-form") return
      lastField = target
      this.syncGuard()
    }, {capture: true, signal})

    this.el.addEventListener("phx:push", ({target, detail}) => {
      const change = pending.get(target)
      // Submitting the form can flush a debounced edit without a separate change event.
      if (!change || !["change", "submit"].includes(detail.eventType)) return
      detail.loadingComplete.then(() => {
        if (signal.aborted || pending.get(target) !== change) return
        pending.delete(target)
        this.syncGuard()
      })
    }, {signal})

    // LiveView handles cancelled Back/Forward traversal and retains the mounted forms.
    window.addEventListener("phx:before-navigate", event => {
      if (dirty() && !window.confirm("Sair e descartar as alterações não salvas?")) {
        event.preventDefault()
        resume()
      }
    }, {signal})

    this.syncGuard()
    this.cleanup = () => {
      listeners.abort()
      window.removeEventListener("beforeunload", beforeUnload)
    }
  },
  updated() { this.syncGuard() },
  destroyed() { this.cleanup() }
}
