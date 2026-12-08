// The browser does as little as possible: LiveView renders everything on the
// server. The four hooks, and the tab title at the end, are the parts only a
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
    // The box's shape as last dealt with: what a scroll is told apart by.
    const seen = () => { this.shape = el.clientHeight + "/" + el.scrollHeight }
    const bottom = () => { el.scrollTop = el.scrollHeight; seen() }
    this.pinned = true
    // What came before is asked for on reaching the top, and when it arrives
    // the page stays on what was being read: it is put above, so the scroll
    // is moved down by as much as was added.
    const earlier = () => {
      const more = el.querySelector("[data-earlier]")
      if (!more || this.before != null) return
      this.before = el.scrollHeight - el.scrollTop
      more.click()
    }
    el.addEventListener("click", (e) => {
      if (e.target.closest("[data-earlier]") && this.before == null) this.before = el.scrollHeight - el.scrollTop
    }, true)
    // Away from the end, an arrow over the message box leads back to it.
    this.mark = () => el.toggleAttribute("data-away", !this.pinned)
    el.addEventListener("click", (e) => {
      if (!e.target.closest("[data-bottom]")) return
      this.pinned = true
      this.mark()
      el.scrollTo({top: el.scrollHeight, behavior: "smooth"})
    })
    // A hand leaves the end, not the page changing shape under it (a window
    // resized, a bar's height, a view put in another's place): a scroll that
    // comes with the box a size nothing here has dealt with yet is followed
    // to the end.
    el.addEventListener("scroll", () => {
      const was = this.shape
      seen()
      if (was !== this.shape && this.pinned) return bottom()
      this.pinned = el.scrollHeight - el.scrollTop - el.clientHeight < 120
      this.mark()
      if (el.scrollTop < 400 && !this.pinned) earlier()
    }, {passive: true})
    this.observer = new MutationObserver(() => {
      if (this.before != null) {
        el.scrollTop = el.scrollHeight - this.before
        clearTimeout(this.settle)
        this.settle = setTimeout(() => { this.before = null }, 150)
      } else if (this.pinned) bottom()
      seen()
    })
    this.observer.observe(el, {childList: true, subtree: true, characterData: true})
    // An image that finishes loading makes the page taller.
    el.addEventListener("load", () => { if (this.pinned) bottom() }, true)
    // A keyboard coming up, or a window resized, makes the page shorter.
    this.sized = new ResizeObserver(() => { if (this.pinned) bottom(); seen() })
    this.sized.observe(el)
    this.handleEvent("sent", () => { this.pinned = true; bottom() })
    // Opened at one message's own address: show that one, not the newest.
    this.handleEvent("at", ({id}) => {
      const item = document.getElementById(id)
      if (item) { this.pinned = false; this.mark(); item.scrollIntoView({block: "nearest"}) }
    })
    bottom()
  },
  // An update from the server rewrites the element's attributes.
  updated() { this.mark() },
  destroyed() { this.observer.disconnect(); this.sized.disconnect() }
}

// NOTHING ON THE PAGE IS DRAGGED INTO THE PAGE. Under a finger a held
// picture or link is lifted by the system as something to drag, and the
// message box then offers to take it: a hold is for looking, not for
// carrying, so on a touch screen the page starts no drag at all. With a
// mouse a picture can still be dragged out to the desktop, but while it is
// over the page nothing lights up to take it, and it cannot be dropped here.
let own = false
addEventListener("dragstart", e => {
  if (matchMedia("(pointer: coarse)").matches) e.preventDefault()
  else own = true
}, true)
addEventListener("dragend", () => { own = false }, true)
for (const kind of ["dragenter", "dragover", "drop"])
  addEventListener(kind, e => { if (own) e.stopImmediatePropagation() }, true)

// FILES DROPPED ON AN AGENT in the left column go to that agent: the page
// goes there and its message box takes them. Files cannot be sent ahead of
// the page that will hold them, so they are carried here across the change
// of page, which is not a reload.
let carried = null
const dropRow = e => e.target.closest?.("[data-drop-agent]")
const withFiles = e => [...(e.dataTransfer?.types || [])].includes("Files")
addEventListener("dragover", e => {
  const row = dropRow(e)
  if (!row || !withFiles(e)) return
  e.preventDefault()
  e.dataTransfer.dropEffect = "copy"
  row.toggleAttribute("data-over", true)
})
addEventListener("dragleave", e => dropRow(e)?.removeAttribute("data-over"))
addEventListener("drop", e => {
  const row = dropRow(e)
  if (!row || !withFiles(e)) return
  e.preventDefault()
  row.removeAttribute("data-over")
  const files = [...e.dataTransfer.files], agent = row.dataset.dropAgent
  if (!files.length) return
  const here = document.querySelector(`#composer[data-agent="${CSS.escape(agent)}"]`)
  if (here) here.dispatchEvent(new CustomEvent("loopyard:files", {detail: files}))
  else { carried = {agent, files}; row.click() }
})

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
      // Some browsers (iOS Safari) give a pasted picture as an item, not a file.
      const data = e.clipboardData
      const files = [...(data?.files || [])]
      const items = [...(data?.items || [])].filter((i) => i.kind === "file").map((i) => i.getAsFile())
      const pasted = (files.length ? files : items).filter(Boolean)
      if (pasted.length) {
        e.preventDefault()
        this.upload("files", pasted)
      }
    })

    // Files dropped on this agent in the left column: now, or carried here.
    const take = files => { this.upload("files", files); box.focus() }
    form.addEventListener("loopyard:files", e => take(e.detail))
    if (carried?.agent === form.dataset.agent) { take(carried.files); carried = null }

    // A tap anywhere else puts the keys away, as a click elsewhere does
    // with a mouse (a touch screen leaves the box in focus). A tap, not a
    // drag: the conversation can be scrolled with the keys up.
    let from = null
    this.down = e => { from = [e.clientX, e.clientY] }
    this.up = e => {
      const tap = from && Math.hypot(e.clientX - from[0], e.clientY - from[1]) < 10
      from = null
      if (tap && document.activeElement === box && !form.contains(e.target)) box.blur()
    }
    addEventListener("pointerdown", this.down, {passive: true})
    addEventListener("pointerup", this.up, {passive: true})

    // Typing again takes back a send that was waiting for the connection.
    box.addEventListener("input", () => this.owe(false))

    form.addEventListener("submit", (e) => {
      // Offline: the text stays where it is and is sent when the page is back.
      if (!window.liveSocket.isConnected()) {
        e.preventDefault()
        e.stopImmediatePropagation()
        this.owe(box.value.trim() !== "")
        return
      }
      this.owe(false)
      setTimeout(() => {
        box.value = ""
        size()
        try { localStorage.removeItem(key) } catch (_) {}
      }, 0)
    }, true)
  },
  destroyed() {
    removeEventListener("pointerdown", this.down)
    removeEventListener("pointerup", this.up)
  },
  owe(on) {
    this.owed = on
    const word = this.el.querySelector("[data-owed]")
    if (word) word.hidden = !on
  },
  reconnected() {
    if (this.owed) this.el.requestSubmit()
  }
}

// COPY. The text is asked of the server when the button is pressed (it is
// not in the page), and goes to the clipboard. Where the browser has no
// clipboard to give (a page not on https or localhost), the text is opened
// instead, to be copied by hand.
Hooks.Copy = {
  mounted() {
    this.el.addEventListener("click", async () => {
      const url = this.el.dataset.url, was = this.el.textContent
      try {
        const text = fetch(url).then((r) => r.text())
        if (window.ClipboardItem && navigator.clipboard?.write) {
          await navigator.clipboard.write([new ClipboardItem({"text/plain": text.then((t) => new Blob([t], {type: "text/plain"}))})])
        } else {
          await navigator.clipboard.writeText(await text)
        }
        this.el.textContent = "Copied"
        setTimeout(() => { this.el.textContent = was }, 1500)
      } catch (_e) {
        window.open(url, "_blank", "noopener")
      }
    })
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
    // A folder picked from the list: the server says the path and it is
    // written into the box here, whether or not the box is in focus. With a
    // keyboard the box is taken up again; on a touch screen the keys go away
    // so the list can be seen.
    this.handleEvent("folder", ({path}) => {
      const b = box()
      b.value = path
      if (matchMedia("(pointer: fine)").matches) { b.focus(); b.setSelectionRange(path.length, path.length) }
      else b.blur()
    })
  }
}

const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")
// Sound: a short tone when an agent finishes, asks, or is in trouble. Off
// until its button is pressed (a browser allows sound only after one), and
// remembered in this browser. Each tone is sines under one gain that rises in
// 10 ms and decays to silence before it is stopped, so nothing clicks.
const TONES = {done: [[523.25, 0], [783.99, 0.09]], ask: [[440, 0], [440, 0.22]], trouble: [[659.25, 0], [622.25, 0.12]]}
// Opened from an iPhone's home screen: the stylesheet needs to know, and
// this is the only place iOS says so.
if (navigator.standalone) document.documentElement.classList.add("app")

// A page that fills the screen never scrolls, but a phone moves it to bring
// a box being typed in above the keys and leaves it there afterwards, with a
// blank band under the message box. Put it back once nothing is typed in.
// In the app the page is pinned to a window that already ends where the keys
// begin, so it is never right for it to be moved, typing or not: WebKit
// still moves it to "show" the box, which left the box at the top of the
// screen over a blank page.
const settle = () => {
  const moved = scrollY || visualViewport?.offsetTop
  const pinned = document.documentElement.classList.contains("app")
  if (moved && document.querySelector(".h-page") && (pinned || !document.activeElement?.matches("input, textarea"))) scrollTo(0, 0)
}
addEventListener("scroll", settle, {passive: true})
visualViewport?.addEventListener("scroll", settle)
visualViewport?.addEventListener("resize", settle)
addEventListener("focusin", () => setTimeout(settle, 50))
addEventListener("focusout", () => setTimeout(settle, 50))

let audio = null, rest = null
// The sound output is open only while a tone plays. Left running, even
// silent, it holds the machine's speakers open, which can be heard on some.
const quiet = () => { clearTimeout(rest); rest = setTimeout(() => { if (audio) audio.suspend() }, 1500) }
const soundOn = () => { try { return localStorage.getItem("loopyard:sound") == "on" } catch (_e) { return false } }
const play = kind => {
  if (!audio || !soundOn() || !TONES[kind]) return
  if (audio.state == "suspended") audio.resume()
  quiet()
  TONES[kind].forEach(([hz, after]) => {
    const at = audio.currentTime + 0.02 + after, osc = audio.createOscillator(), gain = audio.createGain()
    osc.type = "sine"; osc.frequency.value = hz
    gain.gain.setValueAtTime(0.0001, at)
    gain.gain.exponentialRampToValueAtTime(0.12, at + 0.01)
    gain.gain.exponentialRampToValueAtTime(0.0001, at + 0.9)
    osc.connect(gain).connect(audio.destination)
    osc.start(at); osc.stop(at + 1)
  })
}
Hooks.Sound = {
  mounted() {
    const word = () => {
      this.el.querySelector("[data-word]").textContent = soundOn() ? "Sound on" : "Sound off"
      this.el.setAttribute("aria-pressed", soundOn())
    }
    word()
    this.el.addEventListener("click", () => {
      try { localStorage.setItem("loopyard:sound", soundOn() ? "off" : "on") } catch (_e) {}
      audio = audio || new (window.AudioContext || window.webkitAudioContext)()
      word(); play("done")
    })
    // A page opened with sound already on plays from the first press or key anywhere.
    if (soundOn() && !audio) addEventListener("pointerdown", () => {
      audio = audio || new (window.AudioContext || window.webkitAudioContext)()
      quiet()
    }, {once: true})
    this.handleEvent("chime", ({kind}) => play(kind))
  }
}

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

// A row of things to swipe through (`#look`) opens on the one asked for.
addEventListener("loopyard:show", e => e.target.scrollIntoView({inline: "center", block: "nearest"}))

// Share (`data-share`) sends the picture in view: the row is swiped without
// the server hearing of it, so the link is pointed there as it is clicked.
addEventListener("click", e => {
  const a = e.target.closest("a[data-share]"), row = document.getElementById("look")
  if (!a || !row) return
  const mid = row.getBoundingClientRect().left + row.clientWidth / 2
  const slide = [...row.querySelectorAll("[data-slide]")].find(s => {
    const r = s.getBoundingClientRect()
    return r.left <= mid && mid < r.right
  })
  const img = slide && slide.querySelector("[data-zoom] img")
  if (img) a.href = img.src
  else e.preventDefault()
}, true)

// A picture is made larger where it stands (`data-zoom`): two fingers, a
// trackpad's pinch, or two clicks. Its size is its layout, so moving over it
// is the browser's own scrolling, and the place under the fingers stays put.
const zoom = (box, to, x, y) => {
  const img = box.querySelector("img"), was = img.getBoundingClientRect()
  const scale = Math.min(Math.max(to, 1), 8)
  if (!box.zoom) box.fit = [was.width, was.height]
  box.zoom = scale > 1 ? scale : null
  box.style.overscrollBehavior = scale > 1 ? "contain" : ""
  img.style.maxWidth = img.style.maxHeight = scale > 1 ? "none" : ""
  img.style.width = scale > 1 ? box.fit[0] * scale + "px" : ""
  img.style.height = scale > 1 ? box.fit[1] * scale + "px" : ""
  const now = img.getBoundingClientRect()
  box.scrollLeft += now.left + (x - was.left) / was.width * now.width - x
  box.scrollTop += now.top + (y - was.top) / was.height * now.height - y
}
const spread = t => Math.hypot(t[0].clientX - t[1].clientX, t[0].clientY - t[1].clientY)
// While two fingers are down nothing scrolls by itself, the row of slides
// included: a finger that landed first would otherwise drag the page about
// under the pinch.
const still = (box, on) => [box, box.closest("#look")].forEach(el => el && (el.style.overflow = on ? "hidden" : ""))
let pinch = null, tap = null, tapped = null
addEventListener("touchstart", e => {
  const box = e.target.closest("[data-zoom]"), t = e.touches
  if (pinch) still(pinch.box, false)
  pinch = box && t.length == 2 ? {box, spread: spread(t), zoom: box.zoom || 1} : null
  if (pinch) still(box, true)
  tap = box && t.length == 1 ? {box, x: t[0].clientX, y: t[0].clientY, at: e.timeStamp} : null
}, {passive: true})
addEventListener("touchmove", e => {
  if (!pinch || e.touches.length != 2) return
  if (e.cancelable) e.preventDefault()
  const t = e.touches
  zoom(pinch.box, pinch.zoom * spread(t) / pinch.spread, (t[0].clientX + t[1].clientX) / 2, (t[0].clientY + t[1].clientY) / 2)
}, {passive: false})
// Two taps in one place: larger there, or back to the whole picture.
const ended = e => {
  if (pinch) { still(pinch.box, false); pinch = null }
  const t = e.changedTouches[0], was = tap
  tap = null
  if (!was || e.type != "touchend" || e.timeStamp - was.at > 300 || Math.hypot(t.clientX - was.x, t.clientY - was.y) > 10) return
  if (tapped && e.timeStamp - tapped.at < 350 && Math.hypot(t.clientX - tapped.x, t.clientY - tapped.y) < 40) {
    e.preventDefault()
    zoom(was.box, was.box.zoom ? 1 : 3, t.clientX, t.clientY)
    tapped = null
  } else tapped = {x: t.clientX, y: t.clientY, at: e.timeStamp}
}
addEventListener("touchend", ended, {passive: false})
addEventListener("touchcancel", ended)
addEventListener("wheel", e => {
  const box = e.ctrlKey && e.target.closest("[data-zoom]")
  if (!box) return
  e.preventDefault()
  zoom(box, (box.zoom || 1) * Math.exp(-e.deltaY / 100), e.clientX, e.clientY)
}, {passive: false})
// A mouse's two clicks; a finger's two taps were taken above.
addEventListener("dblclick", e => {
  const box = e.target.closest("[data-zoom]")
  if (box && !matchMedia("(pointer: coarse)").matches) zoom(box, box.zoom ? 1 : 3, e.clientX, e.clientY)
})
