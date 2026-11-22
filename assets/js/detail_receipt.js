import {beginRecovery, endRecovery} from "./connection_recovery"

// A save and a transition can lose their acknowledgements independently. Keep
// only opaque receipt references in tab storage. Drafts stay in their forms.
export const DetailReceipt = {
  mounted() {
    this.pending = new Set()
    this.setScope = () => {
      this.key = "instantflow:detail:" + this.el.dataset.receiptScope
      try { this.pending = new Set(JSON.parse(sessionStorage.getItem(this.key) || "[]")) }
      catch { this.pending = new Set() }
    }
    this.persist = () => {
      try {
        if (this.pending.size) sessionStorage.setItem(this.key, JSON.stringify([...this.pending]))
        else sessionStorage.removeItem(this.key)
      } catch { /* Browser storage is optional for an open tab. */ }
    }
    this.submit = event => {
      if (document.documentElement.dataset.connection !== "online") return
      const token = event.target.querySelector?.("input[name=detail_receipt]")?.value
      if (token) {
        this.pending.add(token)
        this.persist()
        this.el.textContent = ""
      }
    }
    this.handleEvent("detail-command-settled", ({token}) => {
      if (this.pending.delete(token)) this.persist()
    })
    this.reconcile = () => {
      if (!this.pending.size || !this.liveSocket.isConnected()) return
      const generation = ++this.generation
      const finish = beginRecovery(this)
      const entries = [...this.pending]
      let confirmed = 0
      const next = start => {
        const tokens = entries.slice(start, start + 25)
        this.pushEvent("detail-receipts", {tokens}, reply => {
          if (this.generation !== generation) return
          confirmed += reply.confirmed.length
          for (const token of tokens) this.pending.delete(token)
          this.persist()
          if (start + tokens.length < entries.length) return next(start + tokens.length)
          finish()
          this.el.textContent = confirmed === entries.length
            ? "Alterações confirmadas. O registro está atualizado."
            : "Não foi possível confirmar todas as alterações. Confira os dados do registro antes de tentar novamente."
        })
      }
      next(0)
    }
    this.generation = 0
    this.setScope()
    document.addEventListener("submit", this.submit, true)
    this.reconcile()
  },
  updated() {
    if (this.key !== "instantflow:detail:" + this.el.dataset.receiptScope) {
      this.generation++
      endRecovery(this)
      this.setScope()
      this.el.textContent = ""
      this.reconcile()
    }
  },
  disconnected() { this.generation++; endRecovery(this) },
  reconnected() { this.reconcile() },
  destroyed() {
    this.generation++
    endRecovery(this)
    document.removeEventListener("submit", this.submit, true)
  },
}
