import { Controller } from "@hotwired/stimulus"

const STORAGE_KEY = "lesson-mode"
const MODES = ["listen", "watch"]
const YOUTUBE_ORIGINS = ["https://www.youtube-nocookie.com", "https://www.youtube.com"]
const PLAYING = 1

// Listen or watch a lesson. Watching plays the YouTube video in the site's
// floating player, which lives outside the page, so the matn reader and the
// tick re-render leave it alone. Only one of the audio and the video plays:
// the video is paused through YouTube's postMessage commands (enablejsapi),
// as the iframe API script is not allowed by the CSP.
// connects to data-controller="lesson-mode"
export default class extends Controller {
  static targets = ["option"]

  connect() {
    this.onMediaPlay = this.onMediaPlay.bind(this)
    this.onMessage = this.onMessage.bind(this)
    document.addEventListener("play", this.onMediaPlay, true)
    window.addEventListener("message", this.onMessage)
    this.apply(this.storedMode())
  }

  disconnect() {
    document.removeEventListener("play", this.onMediaPlay, true)
    window.removeEventListener("message", this.onMessage)
  }

  choose(event) {
    this.apply(event.target.value)
    try { window.localStorage.setItem(STORAGE_KEY, event.target.value) } catch { /* storage unavailable */ }
  }

  play({ params: { url, title } }) {
    this.pauseAudio()
    const player = this.floatingPlayer()
    if (!player) return

    const iframe = this.videoFrame()
    iframe?.addEventListener("load", () => this.listenTo(iframe), { once: true })
    player.loadYouTubeVideo(url, title)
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

  // The lesson player pauses on this event, and saves its position.
  pauseAudio() {
    this.dispatch("watch-started", { target: window })
  }

  onMediaPlay(event) {
    if (event.target.closest?.("#audio-player")) this.command("pauseVideo")
  }

  // After "listening", the embed reports its state; a video started from its
  // own controls pauses the audio.
  onMessage(event) {
    if (!YOUTUBE_ORIGINS.includes(event.origin) || event.source !== this.videoFrame()?.contentWindow) return

    let data
    try { data = typeof event.data === "string" ? JSON.parse(event.data) : event.data } catch { return }
    const state = data?.event === "onStateChange" ? data.info : data?.info?.playerState
    if (state === PLAYING) this.pauseAudio()
  }

  listenTo(iframe) {
    this.post(iframe, { event: "listening", id: "lesson-video", channel: "widget" })
  }

  command(func) {
    const iframe = this.videoFrame()
    if (iframe?.getAttribute("src")) this.post(iframe, { event: "command", func, args: [] })
  }

  post(iframe, message) {
    try {
      iframe.contentWindow?.postMessage(JSON.stringify(message), "*")
    } catch (error) {
      console.warn("YouTube embed unreachable:", error)
    }
  }

  floatingPlayer() {
    const element = document.getElementById("floating-video-player")
    return element && this.application.getControllerForElementAndIdentifier(element, "floating-video")
  }

  videoFrame() {
    return document.querySelector("#floating-video-player iframe")
  }
}
