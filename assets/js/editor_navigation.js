// Section links are local bookmarks. Keep the LiveView forms and streams mounted
// so navigating the editor never submits, resets or recovers a form.
export const EditorNavigation = {
  mounted() {
    const editor = this.el.closest("#workflow-editor")
    const sections = editor.querySelector("#editor-sections")
    const compact = window.matchMedia("(max-width: 760px)")

    const reveal = (target, focus) => {
      const active = target?.closest("[data-editor-panel]")
      if (!active || !editor.contains(active)) return
      for (const panel of editor.querySelectorAll("[data-editor-panel]")) {
        if (panel === active) this.js().removeAttribute(panel, "hidden")
        else this.js().setAttribute(panel, "hidden", "")
      }
      for (const link of sections.querySelectorAll("nav a")) {
        if (link.hash.slice(1) === active.dataset.editorPanel) {
          this.js().setAttribute(link, "aria-current", "location")
          sections.querySelector("#editor-section-name").textContent = link.dataset.sectionName
        } else this.js().removeAttribute(link, "aria-current")
      }
      for (let el = target.parentElement; el && el !== active.parentElement; el = el.parentElement) {
        if (el.tagName === "DETAILS") el.open = true
      }
      if (compact.matches) sections.open = false
      if (focus) {
        if (target.tabIndex < 0) target.tabIndex = -1
        target.focus()
      }
    }
    const fromHash = focus => {
      const id = location.hash.slice(1)
      const target = document.getElementById(id)
      if (target?.closest("[data-editor-panel]")) reveal(target, focus)
      else reveal(document.getElementById(editor.dataset.defaultPanel), focus && !target)
    }
    this.hashChanged = () => fromHash(true)
    this.resizeSections = () => { sections.open = !compact.matches }
    this.follow = event => {
      const link = event.target.closest('a[href^="#"]')
      if (!link || event.ctrlKey || event.metaKey || event.shiftKey || event.altKey || event.button !== 0) return
      // Server-driven links must restore the item or validate the diagnostic before moving focus.
      if (link.hasAttribute("phx-click")) { event.preventDefault(); return }
      reveal(document.getElementById(link.hash.slice(1)), true)
    }
    this.showControl = event => {
      const panel = event.target.closest("[data-editor-panel]")
      if (!panel) return
      reveal(event.target, false)
      history.replaceState(history.state, "", "#" + panel.dataset.editorPanel)
    }
    // A long section keeps the model and its save state in the section menu.
    const headingObserver = new IntersectionObserver(([entry]) => {
      sections.toggleAttribute("data-show-context", entry.boundingClientRect.bottom <= 0)
    })
    headingObserver.observe(editor.querySelector("#authoring-heading"))
    editor.addEventListener("click", this.follow)
    editor.addEventListener("editor:reveal", this.showControl)
    window.addEventListener("hashchange", this.hashChanged)
    compact.addEventListener("change", this.resizeSections)
    this.resizeSections()
    fromHash(false)
    this.cleanup = () => {
      headingObserver.disconnect()
      editor.removeEventListener("click", this.follow)
      editor.removeEventListener("editor:reveal", this.showControl)
      window.removeEventListener("hashchange", this.hashChanged)
      compact.removeEventListener("change", this.resizeSections)
    }
  },
  destroyed() { this.cleanup() }
}
