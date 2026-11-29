import {beginRecovery, endRecovery} from "./connection_recovery"

const prefix = scope => "instantflow:creation:" + scope + "/"
const storageKey = (scope, workflow) => prefix(scope) + workflow

function pending(scope, workflow) {
  const key = workflow ? storageKey(scope, workflow) :
    Object.keys(sessionStorage).find(key => key.startsWith(prefix(scope)))
  return key ? JSON.parse(sessionStorage.getItem(key)) : null
}

function clear({scope, workflow, key}) {
  if (pending(scope, workflow)?.key === key) sessionStorage.removeItem(storageKey(scope, workflow))
}

// This event is mounted on the destination case, including after live navigation.
window.addEventListener("instantflow:case-opened", ({detail}) => clear(detail))

export const CaseCreation = {
  mounted() {
    this.scope = this.el.dataset.scope
    this.workflow = this.el.dataset.workflow
    let recovering
    const retry = this.el.querySelector("[data-retry]")
    const dismiss = this.el.querySelector("[data-dismiss]")
    const show = (message, actionable) => {
      this.el.querySelector("[data-message]").textContent = message
      retry.hidden = dismiss.hidden = !actionable
      this.el.hidden = false
    }
    const params = intent => ({creation_key: intent.key, request: {workflow_id: intent.workflow}})
    const online = () => this.liveSocket.isConnected() && document.documentElement.dataset.connection === "online"

    this.capture = event => {
      const form = event.target
      if (!form.matches("form[data-case-creation]") || !this.el.closest("[data-phx-main]").contains(form) || !online()) return
      const workflow = form.elements.namedItem("request[workflow_id]")?.value || this.workflow
      try {
        const input = form.elements.namedItem("creation_key")
        const intent = pending(this.scope, workflow) || {key: window.crypto.randomUUID?.() || input.defaultValue, workflow}
        sessionStorage.setItem(storageKey(this.scope, workflow), JSON.stringify(intent))
        input.value = intent.key
      } catch {
        event.preventDefault()
        event.stopImmediatePropagation()
        show("Permita o armazenamento nesta aba para iniciar um registro e recuperar a abertura.", false)
      }
    }
    this.reconcile = () => {
      let intent
      try { intent = pending(this.scope, this.workflow) } catch { return }
      if (!intent) return
      recovering = intent
      const finish = beginRecovery(this)
      this.pushEvent("recover-creation", params(intent), reply => {
        finish()
        if (reply?.status === "unknown" && pending(this.scope, intent.workflow)?.key === intent.key) {
          show("A abertura ainda não foi confirmada. Tente novamente para usar a mesma solicitação.", true)
        }
      })
    }
    retry.onclick = () => {
      const intent = recovering && pending(this.scope, recovering.workflow)
      if (intent && online()) this.pushEvent(this.el.dataset.event, params(intent))
    }
    dismiss.onclick = () => {
      if (!online()) return
      if (recovering) clear({scope: this.scope, ...recovering})
      window.location.reload()
    }
    this.handleEvent("case-creation-settled", ack => {
      if (ack.scope !== this.scope) return
      clear(ack)
      endRecovery(this)
      this.el.hidden = true
    })
    document.addEventListener("submit", this.capture, true)
    this.reconcile()
  },
  disconnected() { endRecovery(this) },
  reconnected() { this.reconcile() },
  destroyed() {
    document.removeEventListener("submit", this.capture, true)
    endRecovery(this)
  },
}
