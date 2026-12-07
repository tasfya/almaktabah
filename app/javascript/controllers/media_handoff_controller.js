import { Controller } from "@hotwired/stimulus"

// One media element plays at a time. A page player and the bottom player that
// hold the same record share a data-media-key: the one that starts picks up
// where the other left off, unless the visitor moved it somewhere else first,
// and a page player that took over hands its position back to the bottom
// player when the visitor leaves the page.
// Turbo moves the bottom player into each new page, and moving a media element
// pauses it, so whether it was playing is noted for player#connect to resume.
// The state lives at module level because the controller sits on the
// turbo-permanent bottom player and reconnects on every visit.
const lastPlayed = new Map()
const leftAt = new WeakMap()
const MOVED_SECONDS = 1

export default class extends Controller {
  connect() {
    this.onPlay = this.onPlay.bind(this)
    this.onPause = this.onPause.bind(this)
    this.onLeave = this.onLeave.bind(this)
    this.onRender = this.onRender.bind(this)
    document.addEventListener("play", this.onPlay, true)
    document.addEventListener("pause", this.onPause, true)
    document.addEventListener("turbo:visit", this.onLeave)
    document.addEventListener("turbo:before-render", this.onRender)
  }

  disconnect() {
    document.removeEventListener("play", this.onPlay, true)
    document.removeEventListener("pause", this.onPause, true)
    document.removeEventListener("turbo:visit", this.onLeave)
    document.removeEventListener("turbo:before-render", this.onRender)
  }

  onPlay({ target }) {
    if (!(target instanceof HTMLMediaElement)) return

    const key = target.dataset.mediaKey
    if (key) {
      const previous = lastPlayed.get(key)
      const untouched = Math.abs(target.currentTime - (leftAt.get(target) ?? 0)) < MOVED_SECONDS
      if (previous && previous !== target && previous.isConnected && untouched) target.currentTime = previous.currentTime
      lastPlayed.set(key, target)
    }
    document.querySelectorAll("audio, video").forEach(media => {
      if (media !== target && !media.paused) media.pause()
    })
  }

  onPause({ target }) {
    if (target instanceof HTMLMediaElement) leftAt.set(target, target.currentTime)
  }

  onLeave() {
    document.querySelectorAll("[data-media-key]").forEach(media => {
      const key = media.dataset.mediaKey
      if (this.element.contains(media) || lastPlayed.get(key) !== media) return

      const bottom = this.element.querySelector(`[data-media-key="${key}"]`)
      if (!bottom) return

      const playing = !media.paused
      bottom.currentTime = media.currentTime
      leftAt.set(bottom, bottom.currentTime)
      lastPlayed.set(key, bottom)
      if (playing) bottom.play().catch(() => {})
    })
  }

  onRender() {
    this.element.querySelectorAll("audio").forEach(audio => {
      audio.dataset.resume = (!audio.paused).toString()
    })
  }
}
