import {boardDrag} from "./board_actions"

// A stream patch can remove a focused card without updating the board element.
// Track its original section so keyboard users have a nearby place to continue.
export const BoardFocus = {
  mounted() {
    this.drag = boardDrag(this)
    const fallback = () => document.getElementById(this.el.dataset.boardFallbackId)
    this.remember = event => {
      const link = event.target.closest?.(".stage-board-card :is(a, button)")
      this.focusedCard = link && this.el.contains(link)
        ? {link, column: link.closest(".stage-board-column").id}
        : null
    }
    document.addEventListener("focusin", this.remember)
    document.addEventListener("pointerdown", this.remember)
    this.observer = new MutationObserver(() => {
      const saved = this.focusedCard
      if (!saved || saved.link.isConnected || document.activeElement !== document.body) return
      this.focusedCard = null
      const moved = document.getElementById(saved.link.id)
      const heading = document.getElementById(saved.column)?.querySelector("h3[tabindex], h4[tabindex]")
      const target = moved || heading || fallback()
      target?.focus()
    })
    this.observer.observe(this.el, {childList: true, subtree: true})
    this.handleEvent("board-focus-ticket", ({id}) => {
      requestAnimationFrame(() => {
        const card = document.getElementById(this.el.dataset.boardCardPrefix + id)
        const target = card && this.el.contains(card) ? card : fallback()
        target?.focus()
      })
    })
  },

  disconnected() { this.drag.disconnected() },

  destroyed() {
    this.drag.destroy()
    this.observer.disconnect()
    document.removeEventListener("focusin", this.remember)
    document.removeEventListener("pointerdown", this.remember)
  },
}
