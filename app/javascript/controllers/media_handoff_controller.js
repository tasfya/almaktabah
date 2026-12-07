import { Controller } from "@hotwired/stimulus"

// One media element plays at a time. A page player and the bottom player that
// hold the same record share a data-media-key: the one that starts picks up
// where the other left off, and a page player still playing when the visitor
// leaves the page hands playback back to the bottom player.
// Turbo moves the bottom player into each new page, and moving a media element
// pauses it, so whether it was playing is noted for player#connect to resume.
// The state lives at module level because the controller sits on the
// turbo-permanent bottom player and reconnects on every visit.
const lastPlayed = new Map()

export default class extends Controller {
  connect() {
    this.onPlay = this.onPlay.bind(this)
    this.onLeave = this.onLeave.bind(this)
    this.onRender = this.onRender.bind(this)
    document.addEventListener("play", this.onPlay, true)
    document.addEventListener("turbo:visit", this.onLeave)
    document.addEventListener("turbo:before-render", this.onRender)
  }

  disconnect() {
    document.removeEventListener("play", this.onPlay, true)
    document.removeEventListener("turbo:visit", this.onLeave)
    document.removeEventListener("turbo:before-render", this.onRender)
  }

  onRender() {
    this.element.querySelectorAll("audio").forEach(audio => {
      audio.dataset.resume = (!audio.paused).toString()
    })
  }

  onPlay({ target }) {
    if (!(target instanceof HTMLMediaElement)) return

    const key = target.dataset.mediaKey
    if (key) {
      const previous = lastPlayed.get(key)
      if (previous && previous !== target && previous.isConnected) target.currentTime = previous.currentTime
      lastPlayed.set(key, target)
    }
    document.querySelectorAll("audio, video").forEach(media => {
      if (media !== target && !media.paused) media.pause()
    })
  }

  onLeave() {
    document.querySelectorAll("[data-media-key]").forEach(media => {
      if (media.paused || this.element.contains(media)) return

      const bottom = this.element.querySelector(`[data-media-key="${media.dataset.mediaKey}"]`)
      if (!bottom) return

      bottom.currentTime = media.currentTime
      lastPlayed.set(media.dataset.mediaKey, bottom)
      bottom.play().catch(() => {})
    })
  }
}
