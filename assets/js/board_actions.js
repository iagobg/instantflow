import {beginRecovery, endRecovery} from "./connection_recovery"

const online = hook =>
  hook.liveSocket.isConnected() && document.documentElement.dataset.connection === "online"

function focusSource(root, id) {
  const card = document.getElementById(root.dataset.boardCardPrefix + id)
  const button = card?.closest(".stage-board-card")?.querySelector('button[phx-click="board-review"]')
  const target = (card && root.contains(card) && (button || card)) ||
    document.getElementById(root.dataset.boardFallbackId)
  target?.focus()
}

// Drag is a way to select a destination. Only a confirmed LiveView update moves a card.
export function boardDrag(hook) {
  const root = hook.el
  let drag = null
  const clear = (restore = false) => {
    const source = drag
    drag = null
    root.querySelectorAll("[data-board-drop-target]").forEach(column => {
      delete column.dataset.boardDropTarget
    })
    if (restore && source) focusSource(root, source.id)
  }
  const start = event => {
    const card = event.target.closest('[draggable="true"][data-board-ticket]')
    if (!card) return
    if (!online(hook) || !event.dataTransfer) {
      event.preventDefault()
      return
    }
    clear()
    const source = {id: card.dataset.boardTicket, destinations: new Set()}
    drag = source
    event.dataTransfer.effectAllowed = "move"
    event.dataTransfer.setData("text/plain", source.id)
    hook.pushEvent("board-targets", {id: source.id}, reply => {
      if (drag !== source || !online(hook)) return
      source.destinations = new Set(reply.destinations)
      root.querySelectorAll("[data-board-stage]").forEach(column => {
        if (source.destinations.has(column.dataset.boardStage)) column.dataset.boardDropTarget = ""
      })
    })
  }
  const destination = event => event.target.closest("[data-board-stage]")?.dataset.boardStage
  const over = event => {
    if (!drag || !online(hook) || !drag.destinations.has(destination(event))) return
    event.preventDefault()
    event.dataTransfer.dropEffect = "move"
  }
  const drop = event => {
    if (!drag) return
    event.preventDefault()
    const stage = destination(event)
    if (online(hook) && drag.destinations.has(stage)) {
      const id = drag.id
      clear()
      hook.pushEvent("board-review", {id, destination: stage})
    } else {
      clear(true)
    }
  }
  const end = () => clear(true)
  root.addEventListener("dragstart", start)
  root.addEventListener("dragover", over)
  root.addEventListener("drop", drop)
  root.addEventListener("dragend", end)
  return {
    disconnected: end,
    destroy() {
      clear()
      root.removeEventListener("dragstart", start)
      root.removeEventListener("dragover", over)
      root.removeEventListener("drop", drop)
      root.removeEventListener("dragend", end)
    },
  }
}

// Store only the receipt reference for a submitted decision, scoped to this tab
// and board. A new join can check it even if the original reply never arrived.
export const BoardReceipt = {
  mounted() {
    this.storageKey = () => "instantflow:board-transition:" + this.el.dataset.scopeKey
    this.read = () => {
      try { return this.pending || JSON.parse(sessionStorage.getItem(this.storageKey())) }
      catch { return this.pending }
    }
    this.store = entry => {
      this.pending = entry
      try {
        if (entry) sessionStorage.setItem(this.storageKey(), JSON.stringify(entry))
        else sessionStorage.removeItem(this.storageKey())
      } catch { /* The current connection can still reconcile from memory. */ }
    }
    this.onSubmit = event => {
      const form = event.target
      if (form.id !== "board-review-form" || !online(this)) return
      const token = new FormData(form).get("board_review[token]")
      if (token) {
        this.el.textContent = ""
        this.store({id: form.dataset.ticketId, token})
      }
    }
    document.addEventListener("submit", this.onSubmit, true)
    this.handleEvent("board-command-settled", ({token}) => {
      if (this.read()?.token === token) this.store(null)
    })
    this.reconcile = () => {
      const entry = this.read()
      if (!entry || !this.liveSocket.isConnected()) return
      const key = this.storageKey()
      const finish = beginRecovery(this)
      this.pushEvent("board-receipt", entry, reply => {
        finish()
        if (this.storageKey() !== key || this.read()?.token !== entry.token) return
        this.store(null)
        this.el.textContent = reply.confirmed
          ? "A ação foi confirmada. O quadro está atualizado."
          : "Não foi possível confirmar a ação. Confira o registro antes de decidir novamente."
      })
    }
    this.key = this.storageKey()
    this.reconcile()
  },
  updated() {
    if (this.key !== this.storageKey()) {
      endRecovery(this)
      this.pending = null
      this.key = this.storageKey()
      this.el.textContent = ""
      this.reconcile()
    }
  },
  disconnected() {
    endRecovery(this)
    const form = document.getElementById("board-review-form")
    const board = this.el.closest('[phx-hook="BoardFocus"]')
    if (form && board && document.getElementById("board-review-panel")?.contains(document.activeElement)) {
      focusSource(board, form.dataset.ticketId)
    }
  },
  reconnected() { this.reconcile() },
  destroyed() {
    endRecovery(this)
    document.removeEventListener("submit", this.onSubmit, true)
  },
}
