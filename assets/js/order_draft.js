import {beginRecovery, endRecovery} from "./connection_recovery"

// The token is encrypted by the server and belongs to a single operator and visit.
// Reading it proposes a review. Only the separate registration form can create tickets.
export const OrderDraft = {
  mounted() {
    const prefix = "instantflow:unsent-order:"
    this.storageKey = prefix + this.el.dataset.scope
    this.readDraft = () => {
      try {
        for (const key of Object.keys(sessionStorage).filter(key => key.startsWith(prefix))) {
          const entry = JSON.parse(sessionStorage.getItem(key))
          if (entry.expires_at * 1000 <= Date.now()) sessionStorage.removeItem(key)
        }
        const entry = JSON.parse(sessionStorage.getItem(this.storageKey))
        if (entry) this.pushEvent("inspect-order-draft", {token: entry.token}, beginRecovery(this))
      } catch {
        this.el.textContent = "O navegador não conseguiu recuperar o rascunho desta aba."
      }
    }
    this.handleEvent("order-draft-store", entry => {
      if (entry.scope !== this.el.dataset.scope) return
      try {
        if (entry.token) sessionStorage.setItem(this.storageKey, JSON.stringify(entry))
        else sessionStorage.removeItem(this.storageKey)
      } catch {
        this.el.textContent = "O navegador não conseguiu guardar o rascunho. Mantenha esta aba aberta até registrar."
      }
    })
    this.readDraft()
  },
  reconnected() { this.readDraft() },
  disconnected() { endRecovery(this) },
  destroyed() { endRecovery(this) },
}
