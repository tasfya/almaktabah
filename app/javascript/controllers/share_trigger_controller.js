import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static values = { modalId: String, url: String, title: String }

  open() {
    const modal = document.getElementById(this.modalIdValue)
    if (!modal) return

    if (this.urlValue) {
      modal.dataset.shareModalUrlValue = this.urlValue
      modal.dataset.shareModalTitleValue = this.titleValue
      modal.dataset.shareModalTextValue = this.titleValue
    }
    modal.showModal()
  }
}
