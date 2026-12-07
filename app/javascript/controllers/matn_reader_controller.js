import { Controller } from "@hotwired/stimulus"

const SWIPE_PX = 50
const PLAYERS = ["audio-player-container", "floating-video-player"]

// Full-screen matn pages over the lesson screen. It never navigates, so the
// site's audio player and floating video keep playing. Same z-index as the
// header and the player: DOM order puts it over the header and under them.
// connects to data-controller="matn-reader"
export default class extends Controller {
  static targets = ["dialog", "image", "counter", "previous", "next", "scroller", "bar"]
  static values = { pages: Array, numbers: Array, startPage: Number, lessonPage: Number, counter: String }

  connect() {
    this.onPopState = this.onPopState.bind(this)
    this.onKeyDown = this.onKeyDown.bind(this)
    this.updateTouchAction = this.updateTouchAction.bind(this)
    this.onBeforeVisit = this.onBeforeVisit.bind(this)
    window.addEventListener("popstate", this.onPopState)
  }

  disconnect() {
    window.removeEventListener("popstate", this.onPopState)
    if (!this.isOpen) return

    this.teardown()
    // Replaced while open (a tick re-renders the screen): drop the reader's
    // history entry so back does not land on a stale one.
    if (this.pushed && history.state?.matnReader) history.back()
  }

  get isOpen() {
    return this.hasDialogTarget && this.dialogTarget.open
  }

  // Back closes the reader through a history entry of its own. Turbo answers a
  // popstate to an entry carrying its state with a restore visit, which would
  // re-fetch this page, so the entry under the reader is stripped of it: Turbo
  // then only re-stamps that entry and renders nothing.
  open(event) {
    if (!this.pagesValue.length) return

    event?.preventDefault()
    this.index = this.indexOf(this.startPageValue)
    this.show()
    this.baseState = history.state
    const { turbo, ...rest } = history.state || {}
    history.replaceState(rest, "", window.location.href)
    history.pushState({ ...rest, matnReader: true }, "", window.location.href)
    this.pushed = true
  }

  close() {
    if (!this.isOpen) return

    if (this.pushed) history.back()
    else this.hide()
  }

  next() {
    this.go(this.index + 1)
  }

  previous() {
    this.go(this.index - 1)
  }

  backToLesson() {
    this.go(this.indexOf(this.lessonPageValue))
  }

  pointerDown(event) {
    if (!event.isPrimary || this.zoomed()) {
      this.swipe = null
      return
    }
    this.swipe = { id: event.pointerId, startX: event.clientX, startY: event.clientY, x: event.clientX, y: event.clientY }
  }

  pointerMove(event) {
    if (!this.swipe) return
    if (event.pointerId !== this.swipe.id) {
      this.swipe = null
      return
    }
    this.swipe.x = event.clientX
    this.swipe.y = event.clientY
  }

  // Decided from the last move too, since a browser that claims the drag
  // sends pointercancel without coordinates.
  pointerUp(event) {
    const swipe = this.swipe
    this.swipe = null
    if (!swipe || event.pointerId !== swipe.id) return

    const x = event.type === "pointercancel" ? swipe.x : event.clientX
    const y = event.type === "pointercancel" ? swipe.y : event.clientY
    const dx = x - swipe.startX
    if (Math.abs(dx) < SWIPE_PX || Math.abs(dx) < Math.abs(y - swipe.startY) * 1.5) return

    // An Arabic book turns to the left: a swipe to the right brings the next page.
    if (dx > 0) this.next()
    else this.previous()
  }

  // Only back is handled. Forward onto the reader's entry leaves it closed:
  // Turbo has already given that entry its own state.
  onPopState(event) {
    if (!this.isOpen || event.state?.matnReader) return

    this.pushed = false
    this.hide()
  }

  // A Turbo visit from under the open reader (a link in the player) leaves
  // from the reader's entry: give it Turbo's state back so returning restores
  // this page.
  onBeforeVisit() {
    if (history.state?.matnReader) history.replaceState(this.baseState, "", window.location.href)
    this.pushed = false
  }

  onKeyDown(event) {
    if (event.altKey || event.ctrlKey || event.metaKey) return
    if (event.key === "Escape") {
      event.preventDefault()
      this.close()
    } else if (!this.dialogTarget.contains(event.target)) {
      return
    } else if (event.key === "ArrowLeft") {
      this.next()
    } else if (event.key === "ArrowRight") {
      this.previous()
    }
  }

  // Set through the CSSOM: the CSP carries a nonce, which disables
  // 'unsafe-inline', so a style attribute in the markup is dropped. Left at
  // auto, the browser claims horizontal drags and cancels the swipe.
  updateTouchAction() {
    this.imageTarget.style.touchAction = this.zoomed() ? "pan-x pan-y pinch-zoom" : "pan-y pinch-zoom"
  }

  show() {
    if (this.index === undefined) this.index = this.indexOf(this.startPageValue)
    this.returnFocus = document.activeElement
    this.dialogTarget.show()
    this.makeBackgroundInert()
    this.dockAbovePlayer()
    this.previousOverflow = document.documentElement.style.overflow
    document.documentElement.style.overflow = "hidden"
    document.addEventListener("keydown", this.onKeyDown)
    document.addEventListener("turbo:before-visit", this.onBeforeVisit)
    window.visualViewport?.addEventListener("resize", this.updateTouchAction)
    this.updateTouchAction()
    this.render()
    this.dialogTarget.querySelector("button")?.focus()
  }

  hide() {
    this.teardown()
    this.dialogTarget.close()
    if (this.returnFocus?.isConnected) this.returnFocus.focus()
  }

  teardown() {
    document.documentElement.style.overflow = this.previousOverflow || ""
    document.removeEventListener("keydown", this.onKeyDown)
    document.removeEventListener("turbo:before-visit", this.onBeforeVisit)
    window.visualViewport?.removeEventListener("resize", this.updateTouchAction)
    this.playerObserver?.disconnect()
    this.playerObserver = null
    this.inertElements?.forEach((element) => { element.inert = false })
    this.inertElements = null
  }

  // A non-modal dialog leaves the page behind it focusable: make it inert,
  // except the players docked over the reader.
  makeBackgroundInert() {
    const keep = PLAYERS.map((id) => document.getElementById(id)).filter(Boolean)
    this.inertElements = []
    for (let node = this.dialogTarget; node.parentElement && node !== document.body; node = node.parentElement) {
      for (const sibling of node.parentElement.children) {
        if (sibling === node || sibling.inert || keep.some((player) => sibling.contains(player))) continue
        sibling.inert = true
        this.inertElements.push(sibling)
      }
    }
  }

  // The site players sit above the reader and change height (expanded,
  // captions, stopped, video shown or minimized): keep the page controls
  // clear of the highest one.
  dockAbovePlayer() {
    const players = PLAYERS.map((id) => document.getElementById(id)).filter(Boolean)
    const dock = () => {
      const covered = players
        .filter((player) => !player.classList.contains("hidden"))
        .map((player) => window.innerHeight - player.getBoundingClientRect().top)
      this.dialogTarget.style.paddingBottom = `${Math.round(Math.max(0, ...covered))}px`
    }
    // Next frame, so the video has already moved above a resized audio bar.
    const update = () => requestAnimationFrame(dock)
    dock()
    if ("ResizeObserver" in window) {
      this.playerObserver = new ResizeObserver(update)
      players.forEach((player) => this.playerObserver.observe(player))
    }
  }

  go(index) {
    const clamped = Math.min(Math.max(index, 0), this.pagesValue.length - 1)
    if (clamped === this.index) return

    this.index = clamped
    this.render()
    this.scrollerTarget.scrollTop = 0
  }

  // Only the shown page and its neighbours are fetched.
  render() {
    const pages = this.pagesValue
    this.imageTarget.src = pages[this.index]
    ;[this.index - 1, this.index + 1].forEach((index) => {
      if (index >= 0 && index < pages.length) new Image().src = pages[index]
    })
    this.counterTarget.textContent = this.counterValue
      .replace("%{page}", this.numberAt(this.index))
      .replace("%{total}", this.numberAt(pages.length - 1))
    this.previousTarget.disabled = this.index === 0
    this.nextTarget.disabled = this.index === pages.length - 1
  }

  numberAt(index) {
    return this.numbersValue[index] ?? index + 1
  }

  indexOf(number) {
    const index = this.numbersValue.indexOf(number)
    return index === -1 ? 0 : index
  }

  zoomed() {
    return (window.visualViewport?.scale || 1) > 1.01
  }
}
