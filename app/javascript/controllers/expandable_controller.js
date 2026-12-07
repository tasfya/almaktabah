import { Controller } from "@hotwired/stimulus"

// Shows a clipped block in full and back. The clipping classes are listed in
// data-expandable-collapsed-class so the markup decides how much shows.
export default class extends Controller {
  static targets = ["content", "button", "label"]
  static classes = ["collapsed"]
  static values = { moreLabel: String, lessLabel: String }

  connect() {
    this.buttonTarget.hidden = this.contentTarget.scrollHeight <= this.contentTarget.clientHeight
  }

  toggle() {
    const expanding = this.buttonTarget.getAttribute("aria-expanded") !== "true"
    this.collapsedClasses.forEach(c => this.contentTarget.classList.toggle(c, !expanding))
    this.buttonTarget.setAttribute("aria-expanded", expanding.toString())
    this.labelTarget.textContent = expanding ? this.lessLabelValue : this.moreLabelValue
  }
}
