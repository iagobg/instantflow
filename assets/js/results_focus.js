// Paging moves the reading position after the new stream has rendered.
function focusResult(id, fallback) {
  const target = document.getElementById(id) || document.getElementById(fallback)
  if (!target) return
  target.focus({preventScroll: true})
  target.scrollIntoView({block: "start", inline: "nearest"})
}

window.addEventListener("phx:results-focus", ({detail}) => {
  requestAnimationFrame(() => focusResult(detail.id))
})

// Preserve a reader's focus on passive patches, including a row or pager
// that disappears when another user changes the last result on a page.
const previous = new WeakMap()
export const resultsDOM = {
  onPatchStart(container) {
    const active = document.activeElement
    const collection = active?.closest("[data-results-focus]")
    if (collection && container.contains(active)) {
      previous.set(container, {active, fallback: collection.dataset.resultsFocus})
    }
  },
  onPatchEnd(container) {
    const saved = previous.get(container)
    previous.delete(container)
    if (!saved || (saved.active.isConnected && !saved.active.matches(":disabled"))) return
    if (document.activeElement === document.body || document.activeElement === saved.active) {
      const replacement = document.getElementById(saved.active.id)
      if (replacement && !replacement.matches(":disabled")) replacement.focus({preventScroll: true})
      else focusResult(saved.fallback)
    }
  }
}

export const QueueReturn = {
  mounted() {
    this.queue = this.el.closest("#request-queue")
    this.remember = event => {
      const link = event.target.closest("a[id^='open-request-']")
      if (!link || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
      history.replaceState({...history.state, queueRecord: link.id, queueURL: location.href}, "")
    }
    this.queue.addEventListener("click", this.remember)
    // LiveView finishes its history update and initial scroll after mounting.
    requestAnimationFrame(() => requestAnimationFrame(() => {
      if (!this.el.isConnected) return
      const entry = history.state
      const id = entry?.queueURL === location.href && entry.queueRecord
      const ticket = this.el.dataset.ticket
      if (id || ticket) focusResult(id || "open-request-" + ticket, "requests-count")
    }))
  },
  destroyed() {
    this.queue.removeEventListener("click", this.remember)
  }
}
