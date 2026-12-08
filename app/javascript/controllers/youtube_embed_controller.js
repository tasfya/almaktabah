import { Controller } from "@hotwired/stimulus"
import YouTubeEmbed from "controllers/youtube_embed"

// An inline YouTube embed on a page (lesson, lecture) and the site's audio
// pause each other: other media starting sends the embed a pauseVideo command,
// and the embed starting pauses other media (YouTubeEmbed).
// connects to data-controller="youtube-embed" on the <iframe>
export default class extends Controller {
  connect() {
    this.embed = new YouTubeEmbed(this.element, { id: "page-video" })
    this.listen = () => this.embed.listen()
    this.onMediaPlay = ({ target }) => {
      if (target instanceof HTMLMediaElement) this.embed.command("pauseVideo")
    }
    this.element.addEventListener("load", this.listen)
    document.addEventListener("play", this.onMediaPlay, true)
    this.listen()
  }

  disconnect() {
    this.element.removeEventListener("load", this.listen)
    document.removeEventListener("play", this.onMediaPlay, true)
    this.embed.disconnect()
  }
}
