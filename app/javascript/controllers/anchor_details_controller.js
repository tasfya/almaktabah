import { Controller } from "@hotwired/stimulus"

// Opens the folded <details> that holds the item named in the URL hash, so
// links such as /my/cohorts/1#program_item_5 still land on their row.
export default class extends Controller {
  connect() {
    this.reveal = this.reveal.bind(this)
    window.addEventListener("hashchange", this.reveal)
    this.reveal()
  }

  disconnect() {
    window.removeEventListener("hashchange", this.reveal)
  }

  reveal() {
    let id
    try {
      id = decodeURIComponent(window.location.hash.slice(1))
    } catch {
      return
    }
    if (!id) return

    const target = document.getElementById(id)
    if (!target || !this.element.contains(target)) return

    let folded = false
    for (let details = target.closest("details"); details; details = details.parentElement.closest("details")) {
      if (!details.open) {
        details.open = true
        folded = true
      }
    }
    if (folded) target.scrollIntoView({ block: "start" })
  }
}
