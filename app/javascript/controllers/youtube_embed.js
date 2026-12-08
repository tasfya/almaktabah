const ORIGINS = ["https://www.youtube-nocookie.com", "https://www.youtube.com"]
const PLAYING = 1

// A YouTube embed loaded with enablejsapi=1, driven over postMessage without
// loading YouTube's script. The embed starts reporting its state once it hears
// "listening", which it only does when its player is ready: listen() asks
// until it answers. When it starts playing, every other media on the page is
// paused, so the site's audio and a video never play together.
export default class YouTubeEmbed {
  constructor(iframe, { id, onPlaying } = {}) {
    this.iframe = iframe
    this.id = id
    this.onPlaying = onPlaying
    this.onMessage = this.onMessage.bind(this)
    window.addEventListener("message", this.onMessage)
  }

  listen() {
    this.stopListening()
    this.answered = false
    this.playing = false
    let tries = 0
    this.timer = setInterval(() => {
      if (this.answered || ++tries > 40) return this.stopListening()
      this.post({ event: "listening", id: this.id, channel: "widget" })
    }, 250)
  }

  stopListening() {
    clearInterval(this.timer)
    this.timer = null
  }

  command(func) {
    if (this.iframe.getAttribute("src")) this.post({ event: "command", func, args: [] })
  }

  disconnect() {
    this.stopListening()
    window.removeEventListener("message", this.onMessage)
  }

  post(message) {
    try {
      this.iframe.contentWindow?.postMessage(JSON.stringify(message), "*")
    } catch (error) {
      console.warn("YouTube embed unreachable:", error)
    }
  }

  // Only a change into playing counts: a state report sent just before the
  // embed handled a pauseVideo must not pause the audio that caused it.
  onMessage(event) {
    if (!ORIGINS.includes(event.origin) || event.source !== this.iframe.contentWindow) return

    let data
    try { data = typeof event.data === "string" ? JSON.parse(event.data) : event.data } catch { return }
    this.answered = true
    const state = data?.event === "onStateChange" ? data.info : data?.info?.playerState
    if (state === undefined) return

    if (state === PLAYING && !this.playing) {
      document.querySelectorAll("audio, video").forEach(media => { if (!media.paused) media.pause() })
      this.onPlaying?.()
    }
    this.playing = state === PLAYING
  }
}
