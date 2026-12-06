import { Controller } from "@hotwired/stimulus"

const YOUTUBE_ORIGINS = ["https://www.youtube-nocookie.com", "https://www.youtube.com"]
const PLAYING = 1

export default class extends Controller {
  static targets = ["video", "youtubeIframe", "title", "videoContainer", "minimizeBtn"]

  connect() {
    this.setupMobileOptimizations()
    this.isMinimized = false
    this.stayAboveAudioPlayer()
    this.syncWithAudioPlayer()
  }

  // A YouTube embed loaded with enablejsapi (the learner lesson video) and the
  // site's audio pause each other, on whatever page the learner is: the audio
  // starting sends the embed a pauseVideo command, and the embed starting to
  // play dispatches floating-video:youtube-playing, which the learner player
  // pauses on. Other embeds ignore the command and report no state.
  syncWithAudioPlayer() {
    this.onMediaPlay = (event) => {
      if (event.target.closest?.("#audio-player")) this.youtubeCommand("pauseVideo")
    }
    this.onMessage = this.onMessage.bind(this)
    document.addEventListener("play", this.onMediaPlay, true)
    window.addEventListener("message", this.onMessage)
  }

  // Only a change into playing counts: a state report sent just before the
  // embed handled a pauseVideo must not pause the audio that caused it.
  onMessage(event) {
    if (!YOUTUBE_ORIGINS.includes(event.origin) || event.source !== this.youtubeIframeTarget.contentWindow) return

    let data
    try { data = typeof event.data === "string" ? JSON.parse(event.data) : event.data } catch { return }
    this.youtubeAnswered = true
    const state = data?.event === "onStateChange" ? data.info : data?.info?.playerState
    if (state === undefined) return

    if (state === PLAYING && !this.youtubePlaying) this.dispatch("youtube-playing", { target: window })
    this.youtubePlaying = state === PLAYING
  }

  // The embed starts reporting its state once it hears "listening", which it
  // only does when its player is ready: ask until it answers.
  listenToYouTube() {
    this.stopListening()
    this.youtubeAnswered = false
    this.youtubePlaying = false
    let tries = 0
    this.listenTimer = setInterval(() => {
      if (this.youtubeAnswered || ++tries > 40) return this.stopListening()
      this.youtubePost({ event: "listening", id: "floating-video", channel: "widget" })
    }, 250)
  }

  stopListening() {
    clearInterval(this.listenTimer)
    this.listenTimer = null
  }

  youtubeCommand(func) {
    if (this.youtubeIframeTarget.getAttribute("src")) this.youtubePost({ event: "command", func, args: [] })
  }

  youtubePost(message) {
    try {
      this.youtubeIframeTarget.contentWindow?.postMessage(JSON.stringify(message), "*")
    } catch (error) {
      console.warn("YouTube embed unreachable:", error)
    }
  }

  // Both players are fixed to the bottom of the screen: keep the video clear
  // of the audio bar, which changes height (expanded, captions, stopped).
  stayAboveAudioPlayer() {
    const audio = document.getElementById("audio-player-container")
    if (!audio || !("ResizeObserver" in window)) return

    const update = () => {
      const height = Math.round(audio.getBoundingClientRect().height)
      this.element.style.bottom = height > 0 ? `${height + 8}px` : ""
    }
    this.audioObserver = new ResizeObserver(update)
    this.audioObserver.observe(audio)
    update()
  }

  setupMobileOptimizations() {
    this.adjustForMobile()
    window.addEventListener("orientationchange", () => {
      setTimeout(() => this.adjustForMobile(), 100)
    })
  }

  adjustForMobile() {
    if (window.innerWidth < 768 && window.innerWidth < 380) {
      this.element.classList.remove("w-80")
      this.element.classList.add("w-72")
    }
  }

  loadVideo(videoUrl, videoType, videoTitle) {

    this.youtubeIframeTarget.classList.add("hidden")
    this.youtubeIframeTarget.src = ""

    this.videoTarget.innerHTML = `<source src="${videoUrl}" type="${videoType}">`
    this.videoTarget.load()
    this.videoTarget.classList.remove("hidden")
    this.titleTarget.textContent = videoTitle

    this.show()
    if (window.innerWidth < 768) {
      this.showMobileControlsHint()
    }
  }

  loadYouTubeVideo(youtubeUrl, videoTitle) {
    this.videoTarget.pause?.()
    this.videoTarget.classList.add("hidden")

    this.youtubeIframeTarget.src = youtubeUrl
    this.youtubeIframeTarget.classList.remove("hidden")
    if (youtubeUrl.includes("enablejsapi=1")) this.listenToYouTube()
    else this.stopListening()

    this.titleTarget.textContent = videoTitle
    this.show()

  }

  showMobileControlsHint() {
    const video = this.videoTarget
    video.classList.remove("hidden")
    video.setAttribute("controls", true)

    const playPromise = video.play()
    if (playPromise !== undefined) {
      playPromise.catch(() => {
        console.log("Auto-play prevented by browser policy")
      })
    }
  }

  toggleMinimize() {
    this.isMinimized ? this.maximize() : this.minimize()
  }

  minimize() {
    this.isMinimized = true
    this.videoContainerTarget.classList.add("hidden")
    this.element.classList.add("w-full", "md:w-48")
    this.element.classList.remove("w-72", "w-80", "md:w-96")

    this.minimizeBtnTarget.innerHTML = `
      <svg class="size-3" fill="none" stroke="currentColor" viewBox="0 0 24 24">
        <path stroke-linecap="round" stroke-linejoin="round" stroke-width="2" d="M12 6v6m0 0v6m0-6h6m-6 0H6"/>
      </svg>
    `
  }

  maximize() {
    this.isMinimized = false
    this.videoContainerTarget.classList.remove("hidden")
    this.element.classList.remove("w-full", "md:w-48")
    this.element.classList.add("w-80", "md:w-96")

    this.minimizeBtnTarget.innerHTML = `
      <svg class="size-3" fill="none" stroke="currentColor" viewBox="0 0 24 24">
        <path stroke-linecap="round" stroke-linejoin="round" stroke-width="2" d="M18 12H6"/>
      </svg>
    `

  }

  show() {
    console.log("Showing video player")
    this.element.classList.remove("hidden")
    this.adjustForMobile()

    if (this.isMinimized) {
      this.maximize()
    }
  }

  close() {
    this.element.classList.add("hidden")

    if (this.videoTarget.pause) {
      this.videoTarget.pause()
    }
    this.videoTarget.classList.add("hidden")
    this.stopListening()
    this.youtubeIframeTarget.src = ""
    this.youtubeIframeTarget.classList.add("hidden")
  }

  isVisible() {
    return !this.element.classList.contains("hidden")
  }

  disconnect() {
    this.audioObserver?.disconnect()
    this.stopListening()
    document.removeEventListener("play", this.onMediaPlay, true)
    window.removeEventListener("message", this.onMessage)
    window.removeEventListener("orientationchange", this.adjustForMobile)
  }
}
