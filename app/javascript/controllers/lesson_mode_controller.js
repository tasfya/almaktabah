import { Controller } from "@hotwired/stimulus"

const STORAGE_KEY = "lesson-mode"
const MODES = ["listen", "watch"]

// Listen or watch a lesson. Watching plays the YouTube video in the site's
// floating player, which lives outside the page, so the matn reader and the
// tick re-render leave it alone; that player and the audio then pause each
// other (floating_video_controller).
// connects to data-controller="lesson-mode"
export default class extends Controller {
  static targets = ["option"]

  connect() {
    this.apply(this.storedMode())
  }

  choose(event) {
    this.apply(event.target.value)
    try { window.localStorage.setItem(STORAGE_KEY, event.target.value) } catch { /* storage unavailable */ }
  }

  // The lesson player pauses on watch-started, and saves its position.
  play({ params: { url, title } }) {
    this.dispatch("watch-started", { target: window })
    const element = document.getElementById("floating-video-player")
    const player = element && this.application.getControllerForElementAndIdentifier(element, "floating-video")
    player?.loadYouTubeVideo(url, title)
  }

  apply(mode) {
    this.optionTargets.forEach((option) => { option.checked = option.value === mode })
    this.element.querySelectorAll("[data-lesson-mode-for]").forEach((element) => {
      element.hidden = element.dataset.lessonModeFor !== mode
    })
  }

  storedMode() {
    let mode = null
    try { mode = window.localStorage.getItem(STORAGE_KEY) } catch { mode = null }
    return MODES.includes(mode) ? mode : "listen"
  }
}
