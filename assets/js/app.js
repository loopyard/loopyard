// The browser does as little as possible: LiveView renders everything on the
// server. The three hooks, and the tab title at the end, are the parts only a
// browser can do.
import "phoenix_html"
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"

const Hooks = {}

// Keeps the conversation at the bottom while new output arrives, unless the
// reader has scrolled up to look at something.
Hooks.Scroll = {
  mounted() {
    const el = this.el
    const bottom = () => { el.scrollTop = el.scrollHeight }
    this.pinned = true
    el.addEventListener("scroll", () => {
      this.pinned = el.scrollHeight - el.scrollTop - el.clientHeight < 120
    }, {passive: true})
    this.observer = new MutationObserver(() => { if (this.pinned) bottom() })
    this.observer.observe(el, {childList: true, subtree: true, characterData: true})
    // An image that finishes loading makes the page taller.
    el.addEventListener("load", () => { if (this.pinned) bottom() }, true)
    this.handleEvent("sent", () => { this.pinned = true; bottom() })
    bottom()
  },
  destroyed() { this.observer.disconnect() }
}

// The message box: grows with its text, sends on Enter where there is a real
// keyboard, keeps an unsent draft, and never clears text it could not send.
Hooks.Composer = {
  mounted() {
    const form = this.el
    const box = form.querySelector("textarea")
    const key = "draft:" + form.dataset.agent
    const size = () => {
      box.style.height = "auto"
      box.style.height = Math.min(box.scrollHeight, 240) + "px"
    }
    try { box.value = localStorage.getItem(key) || "" } catch (_) {}
    size()

    box.addEventListener("input", () => {
      size()
      try { localStorage.setItem(key, box.value) } catch (_) {}
    })

    box.addEventListener("keydown", (e) => {
      const touch = window.matchMedia("(pointer: coarse)").matches
      if (e.key === "Enter" && !e.shiftKey && !e.isComposing && !touch) {
        e.preventDefault()
        form.requestSubmit()
      }
    })

    box.addEventListener("paste", (e) => {
      const images = [...(e.clipboardData?.files || [])].filter((f) => f.type.startsWith("image/"))
      if (images.length) {
        e.preventDefault()
        this.upload("images", images)
      }
    })

    form.addEventListener("submit", (e) => {
      // Offline: keep the text where it is rather than lose it.
      if (!window.liveSocket.isConnected()) {
        e.preventDefault()
        e.stopImmediatePropagation()
        return
      }
      setTimeout(() => {
        box.value = ""
        size()
        try { localStorage.removeItem(key) } catch (_) {}
      }, 0)
    }, true)
  }
}

// The folder search: the arrow keys move between the box and what was found,
// and choosing something puts the cursor back in the box. Only the focus is
// moved here; what is found and what a choice does are the server's.
Hooks.Picker = {
  mounted() {
    const box = () => this.el.querySelector("input[type=text]")
    this.el.addEventListener("keydown", (e) => {
      if (e.key !== "ArrowDown" && e.key !== "ArrowUp") return
      const stops = [box(), ...this.el.querySelectorAll("#found button, #found a")]
      const next = stops[stops.indexOf(document.activeElement) + (e.key === "ArrowDown" ? 1 : -1)]
      if (next) { e.preventDefault(); next.focus() }
    })
    this.el.addEventListener("click", (e) => { if (e.target.closest("button")) box().focus() })
  },
  updated() {
    const b = this.el.querySelector("input[type=text]")
    if (document.activeElement === b) b.setSelectionRange(b.value.length, b.value.length)
  }
}

const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")
const liveSocket = new LiveSocket("/live", Socket, {params: {_csrf_token: csrfToken}, hooks: Hooks})

// A tab left in the background says what its agent is doing ("shop · Needs
// you"). LiveView puts a changed title on the next animation frame, and a tab
// nobody is looking at has none, so its title would wait until it is looked
// at. Set it as the change arrives instead.
liveSocket.socket.onMessage(({event, payload}) => {
  const change = event === "diff" ? payload : payload?.response?.diff || payload?.response?.rendered
  if (change && typeof change.t === "string" && change.t.trim() !== "") document.title = change.t
})

liveSocket.connect()
window.liveSocket = liveSocket
