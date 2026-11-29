export const QueueSheets = {
  mounted() {
    const queue = this.el.closest("#request-queue")
    const mobile = window.matchMedia("(max-width: 720px)")
    const listeners = new AbortController()
    const {signal} = listeners
    // A streamed option can disappear, or the focused paging button can become disabled.
    const watchControls = new MutationObserver(() => {
      const panel = queue.querySelector("dialog:modal")
      const focused = document.activeElement
      if (!panel || (panel.contains(focused) && !focused.matches(":disabled"))) return
      const next = panel.querySelector("#queue-view-choices .queue-choice, select:enabled") ||
        panel.querySelector("button:enabled")
      next?.focus()
    })

    function openSheet(panel, trigger) {
      // A touch or pointer activation does not always focus the invoker.
      // showModal remembers it and restores focus on close, Escape or light dismissal.
      trigger.focus({preventScroll: true})
      panel.showModal()
      watchControls.observe(panel, {subtree: true, childList: true, attributeFilter: ["disabled"]})
    }

    queue.addEventListener("close", () => {
      if (!queue.querySelector("dialog:modal")) watchControls.disconnect()
    }, {capture: true, signal})

    queue.addEventListener("click", event => {
      if (!mobile.matches) return
      const button = event.target.closest("button[popovertarget]")
      const panel = button?.popoverTargetElement
      if (!(panel instanceof HTMLDialogElement)) return

      if (button.popoverTargetAction === "hide") {
        panel.close()
      } else {
        event.preventDefault()
        openSheet(panel, button)
      }
    }, {signal})

    function syncMode() {
      const panel = queue.querySelector(mobile.matches ? "dialog:popover-open" : "dialog:modal")
      if (!panel) return
      const trigger = queue.querySelector(`button[popovertarget="${panel.id}"]:not([popovertargetaction])`)
      const focused = document.activeElement
      if (mobile.matches) {
        panel.hidePopover()
        openSheet(panel, trigger)
      } else {
        panel.close()
        panel.showPopover({source: trigger})
      }
      if (panel.contains(focused)) focused.focus()
    }
    mobile.addEventListener("change", syncMode, {signal})
    syncMode()

    this.cleanup = () => {
      listeners.abort()
      watchControls.disconnect()
    }
  },
  destroyed() { this.cleanup() }
}
