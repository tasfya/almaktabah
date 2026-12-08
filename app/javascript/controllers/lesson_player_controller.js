import { Controller } from "@hotwired/stimulus"

const SPEEDS = [1, 1.25, 1.5, 1.75, 2]
const SAVE_EVERY_MS = 15000
const BACK_SECONDS = 15
const FORWARD_SECONDS = 30
const TICK_PROMPT_REMAINING_SECONDS = 60

// Learner lesson player: skip, speed and resume around the site's <audio>.
// connects to data-controller="lesson-player"
export default class extends Controller {
  static targets = ["back", "forward", "speed", "tickPrompt"]
  static values = { positionUrl: String, startAt: Number, savedAt: Number, storageKey: String }

  connect() {
    this.audio = this.element.querySelector("audio")
    if (!this.audio) return

    this.lastSaved = null
    this.nearEnd = false
    this.listeners = {
      loadedmetadata: () => this.resume(),
      play: () => this.onPlay(),
      pause: () => this.onPause(),
      ended: () => { this.save(0); this.revealTickPrompt() },
      timeupdate: () => this.checkNearEnd(),
      seeked: () => this.checkNearEnd(),
      durationchange: () => this.checkNearEnd()
    }
    Object.entries(this.listeners).forEach(([name, fn]) => this.audio.addEventListener(name, fn))
    this.onVisible = () => { if (document.visibilityState === "visible") this.checkNearEnd() }
    document.addEventListener("visibilitychange", this.onVisible)

    this.applySpeed(this.storedSpeed())
    if (this.audio.readyState >= 1) this.resume()
  }

  disconnect() {
    if (!this.audio) return

    this.stopTimer()
    Object.entries(this.listeners).forEach(([name, fn]) => this.audio.removeEventListener(name, fn))
    document.removeEventListener("visibilitychange", this.onVisible)
    if (!this.audio.ended) this.save()
  }

  pause() {
    this.audio?.pause()
  }

  back() {
    this.audio.currentTime = Math.max(this.audio.currentTime - BACK_SECONDS, 0)
  }

  forward() {
    const target = this.audio.currentTime + FORWARD_SECONDS
    this.audio.currentTime = Number.isFinite(this.audio.duration) ? Math.min(target, this.audio.duration) : target
  }

  cycleSpeed() {
    const index = SPEEDS.indexOf(this.audio.playbackRate)
    const speed = SPEEDS[(index + 1) % SPEEDS.length]
    this.applySpeed(speed)
    this.store("player-speed", String(speed))
  }

  // Runs once metadata is known, so the duration can bound the seek. Nothing
  // is saved before it, or an early pause would overwrite the saved position.
  // The player sits in a turbo-permanent container and reconnects on every
  // visit, so the flag lives on the <audio>: only a newly loaded lesson resumes.
  get resumed() {
    return this.audio.dataset.resumed === "true"
  }

  resume() {
    if (this.resumed) return

    this.audio.dataset.resumed = "true"
    this.applySpeed(this.storedSpeed())
    const start = this.startSeconds()
    if (start > 0 && (!Number.isFinite(this.audio.duration) || start < this.audio.duration - 5)) {
      this.audio.currentTime = start
    }
  }

  // The browser copy exists only while the last save from this device failed;
  // it wins unless the server has a newer save (e.g. from another device).
  startSeconds() {
    let local = null
    try { local = JSON.parse(this.read(this.storageKeyValue)) } catch { local = null }
    if (Number.isInteger(local?.seconds) && local.seconds > 0 && !(local.at < this.savedAtValue)) return local.seconds
    return this.startAtValue
  }

  // The "did you finish?" prompt waits for the last minute (or the end) and
  // then stays, so a learner who listened with the screen locked finds it.
  checkNearEnd() {
    const { duration, currentTime } = this.audio
    if (this.audio.ended || (Number.isFinite(duration) && duration - currentTime <= TICK_PROMPT_REMAINING_SECONDS)) {
      this.revealTickPrompt()
    }
  }

  revealTickPrompt() {
    this.nearEnd = true
    if (this.hasTickPromptTarget) this.tickPromptTarget.hidden = false
  }

  // A tick or untick replaces the prompt; an unticked one comes back hidden.
  tickPromptTargetConnected(element) {
    if (this.nearEnd) element.hidden = false
  }

  onPlay() {
    this.setMediaSessionHandlers()
    this.stopTimer()
    this.timer = setInterval(() => this.save(), SAVE_EVERY_MS)
  }

  onPause() {
    this.stopTimer()
    if (!this.audio.ended) this.save()
  }

  stopTimer() {
    if (this.timer) clearInterval(this.timer)
    this.timer = null
  }

  save(seconds = Math.floor(this.audio.currentTime || 0)) {
    if (!this.resumed || seconds === this.lastSaved) return

    this.lastSaved = seconds
    const token = document.querySelector("meta[name='csrf-token']")?.content
    fetch(this.positionUrlValue, {
      method: "PATCH",
      headers: { "X-CSRF-Token": token || "" },
      body: new URLSearchParams({ seconds: String(seconds) }),
      credentials: "same-origin",
      keepalive: true
    }).then((response) => {
      if (response.ok) this.remove(this.storageKeyValue)
      else this.keepLocally(seconds)
    }).catch(() => this.keepLocally(seconds))
  }

  keepLocally(seconds) {
    this.store(this.storageKeyValue, JSON.stringify({ seconds, at: Date.now() }))
  }

  // The site player sets 10 s handlers when it connects; the learner player
  // replaces them on each play so they match the on-screen buttons.
  setMediaSessionHandlers() {
    if (!("mediaSession" in navigator)) return

    try {
      navigator.mediaSession.setActionHandler("seekbackward", () => this.back())
      navigator.mediaSession.setActionHandler("seekforward", () => this.forward())
    } catch (error) {
      console.warn("Media Session seek handlers unavailable:", error)
    }
  }

  applySpeed(speed) {
    this.audio.defaultPlaybackRate = speed
    this.audio.playbackRate = speed
    if (this.hasSpeedTarget) this.speedTarget.textContent = `${speed}×`
  }

  storedSpeed() {
    const speed = Number.parseFloat(this.read("player-speed"))
    return SPEEDS.includes(speed) ? speed : 1
  }

  read(key) {
    try { return window.localStorage.getItem(key) } catch { return null }
  }

  store(key, value) {
    try { window.localStorage.setItem(key, value) } catch { /* storage unavailable */ }
  }

  remove(key) {
    try { window.localStorage.removeItem(key) } catch { /* storage unavailable */ }
  }
}
