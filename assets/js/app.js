// The browser does as little as possible: LiveView renders everything on the
// server. The four hooks, and the tab title at the end, are the parts only a
// browser can do.
import "phoenix_html"
import {commandPicker} from "./commands"
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import {dictate, dictating, draftsChanged, filesWait} from "./dictation"
import {keepListening, sharesMicrophone} from "hyperkit/elixir/priv/static/dictation.js"
import {settle, fromServer, onMessage} from "hyperkit/elixir/priv/static/shell.js"
import {outbox, newStamp, beforeJoined} from "./outbox"
import {Uploaders, dropUpload, howFar, hurry, words} from "./uploads"
import * as purchases from "hyperkit/elixir/priv/static/purchases.js"

const Hooks = {}

// A dismissed popover can still have a disclosure open. Start with the
// current values on each visit, including after Escape or a click outside.
document.addEventListener("beforetoggle", event => {
  if (event.newState !== "closed" || !event.target.matches(".panel-popover")) return
  const open = event.target.querySelectorAll("[data-picker-field][open] > summary")
  for (const summary of [...open].reverse()) summary.click()
}, true)

// Chat blocks cross-origin images, including previews on another port.
// Keep the original destination available on tap without fetching it for
// the reader. A failed image may already be inside a link.
function imageFallback(image) {
  if (!image.matches?.(".markdown-body img") || !image.complete || image.naturalWidth) return
  const label = image.alt.trim() || "Open image"
  if (image.closest("a")) return image.replaceWith(document.createTextNode(label))
  if (!/^https?:\/\//i.test(image.src)) return
  const link = document.createElement("a")
  link.href = image.src
  link.textContent = label
  link.target = "_blank"
  link.rel = "noopener noreferrer"
  image.replaceWith(link)
}
document.addEventListener("error", event => imageFallback(event.target), true)
// Initial HTML can finish loading before this script runs.
document.querySelectorAll(".markdown-body img").forEach(imageFallback)

// Drafts are already here. Fetch a saved message once, only on demand,
// and let its text go when its card leaves the conversation window.
const turnText = new WeakMap()

function previewDraft(card, text) {
  const excerpt = card.querySelector("[data-turn-excerpt]")
  const limit = Number(excerpt.dataset.previewChars)
  const lines = Number(excerpt.dataset.previewLines)
  let preview = text.split("\n", lines).join("\n")
  if (preview.length > limit && Intl.Segmenter) {
    // Match String.slice/3 on the server, including emoji.
    let count = 0
    for (const {index} of new Intl.Segmenter().segment(preview)) {
      if (count++ === limit) { preview = preview.slice(0, index); break }
    }
  } else if (preview.length > limit) {
    preview = Array.from(preview.slice(0, limit * 2)).slice(0, limit).join("")
  }
  const paragraph = excerpt.querySelector("[data-send-text]")
  paragraph.textContent = preview
  if (preview === text) {
    paragraph.classList.remove("line-clamp-6")
  } else {
    const details = excerpt.querySelector("details")
    turnText.set(details, text)
    details.hidden = false
  }
}

// A message this page has and the transcript does not yet: its card, from
// the page's own template, and what it is waiting for.
const outgoingCard = ({stamp, text, files}, state) => {
  const outgoing = document.getElementById("outgoing")
  const template = outgoing?.querySelector("template")
  if (!template) return null
  const count = Array.isArray(files) ? files.length : files || 0
  const card = template.content.firstElementChild.cloneNode(true)
  card.dataset.outgoing = stamp
  previewDraft(card, text.trim())
  const line = card.querySelector("[data-send-files]")
  line.textContent = count === 1 ? "1 attachment" : count + " attachments"
  line.hidden = !count
  if (state) card.querySelector("[data-send-state]").textContent = state
  outgoing.append(card)
  return card
}

// iOS exposes a summary and its text as two buttons unless the summary
// carries the name and its visible label is hidden from accessibility.
function labelTurn(details, text) {
  const label = details.querySelector("[data-show-text]")
  label.dataset.original ||= label.textContent
  label.textContent = text ?? label.dataset.original
  label.parentElement.setAttribute("aria-label", label.textContent)
}

async function loadTurn(details) {
  if (turnText.has(details)) return true
  if (details.hasAttribute("aria-busy")) return false
  details.setAttribute("aria-busy", "true")
  labelTurn(details, "Loading…")
  try {
    const response = await fetch(details.dataset.turnRaw, {redirect: "error"})
    if (!response.ok || !response.headers.get("content-type")?.startsWith("text/plain")) throw new Error()
    turnText.set(details, await response.text())
    labelTurn(details)
    return true
  } catch {
    labelTurn(details, "Couldn’t load message. Try again")
    return false
  } finally {
    details.removeAttribute("aria-busy")
  }
}

// Keeps the conversation at the bottom while new output arrives, unless the
// reader has scrolled up to look at something; then it keeps what is being
// read where it is, whatever is put in or taken out above it.
Hooks.Scroll = {
  mounted() {
    const el = this.el
    // What is being read stays where it is while things come in or go above
    // it: the browser's own scroll anchoring does that under a mouse or a
    // trackpad. Not under a finger: Safari on a phone says it anchors, but
    // while a finger or its fling scrolls, neither its anchoring nor a
    // scroll set here takes. A piece put above left the reader at its top,
    // which asked for the next: one flick up went through 800 messages
    // (Brad, 2026-12-24). There it is kept here (`note`, `keep`), with the
    // browser's off (app.css, the same media query).
    const anchored = CSS.supports?.("overflow-anchor", "auto") && !matchMedia("(any-pointer: coarse)").matches
    // The box's shape as last dealt with: what a scroll is told apart by.
    const seen = () => {
      this.shape = el.clientHeight + "/" + el.scrollHeight
      this.end = el.scrollHeight - el.clientHeight
    }
    // Back at the very end by hand, measured against the end as last seen:
    // output that came in the same frame moved the end on before the scroll
    // was looked at, and a reader scrolling down to it never caught it.
    const reached = () => !short() && el.scrollTop >= (this.end ?? Infinity) - 1
    // Where the scroll was last seen, ours or the reader's: a scroll up from
    // it is the reader's, as nothing here ever scrolls up while following.
    const bottom = () => { if (this.held) hold(0); el.scrollTop = el.scrollHeight; seen(); this.top = this.stood = el.scrollTop }
    // Following the end as words come in: the end stays where it is, in
    // the same frame as the words, and what came before moves up. What
    // stands at the end (Claude's working line, the message box) never
    // moves. (It used to ease to the new end over a quarter second: each new
    // paragraph pushed the working line down behind the box and brought it
    // back, a bob on every arrival.)
    this.pinned = true
    // A change to the page waiting for the next frame to be dealt with.
    let queued = false
    // The page holds a window of the conversation (AgentLive `@window`):
    // pieces are asked for on nearing either end of it, and while it stops
    // short of the newest item it ends in `[data-later]`, and is not the end.
    const short = () => el.querySelector("[data-later]")
    // The item at the top of what is seen, and how far down the
    // conversation it stands: after a change, the scroll is moved by as much
    // as it moved, so it stays in its place on the screen. Found by halves,
    // as it is looked for on every scroll.
    const list = () => el.querySelector("[phx-update=stream]")?.children || []
    const offset = (item) =>
      item.getBoundingClientRect().top - el.getBoundingClientRect().top + el.scrollTop
    // Browsers anchor nothing at the very top (a scroll of 0), where a fast
    // fling lands as earlier pieces arrive: there the hook still keeps it.
    const note = () => {
      if (anchored && el.scrollTop > 0) { this.anchor = null; return }
      const items = list(), top = el.scrollTop
      let lo = 0, hi = items.length - 1, found = null
      while (lo <= hi) {
        const mid = (lo + hi) >> 1
        let i = mid
        while (i <= hi && items[i].offsetParent === null) i++ // hidden
        if (i > hi) { hi = mid - 1; continue }
        const at = offset(items[i])
        if (at + items[i].offsetHeight > top) { found = [items[i], at]; hi = mid - 1 } else lo = i + 1
      }
      this.anchor = found
    }
    const keep = () => {
      const [item, was] = this.anchor || []
      if (!item?.isConnected) return
      const moved = offset(item) - was
      if (!moved) return
      if (anchored) { el.scrollTop += moved; return }
      const top = stood()
      if (!this.moving) return scrollFor(moved, top)
      hold(this.held + moved)
      if (el.scrollTop !== top) el.scrollTop = top
    }
    // Where it stood before the change. A page made shorter near its end is
    // moved up by the browser as soon as anything is measured, and that is
    // not where the reader was.
    this.stood = null
    const stood = () => {
      const end = el.scrollHeight - el.clientHeight, now = el.scrollTop
      return this.stood > now && Math.abs(now - end) <= 1 ? this.stood : now
    }
    // While it moves under a finger the scroll cannot be set: what came in
    // above is taken up by the content standing that much higher (`--held`,
    // app.css), and nothing seen moves. Once it is still, that becomes the
    // scroll it stands for. Till then a fling stops where the page began.
    this.held = 0
    this.moving = false
    const hold = (px) => {
      this.held = px
      if (px) el.style.setProperty("--held", -px + "px")
      else el.style.removeProperty("--held")
    }
    // A scroll set just as a finger comes down is dropped, before the page
    // has heard of the finger: seen by the scroll standing nearer where it
    // was than where it was put, and held again, before it is drawn.
    let put = null
    const scrollFor = (px, was = el.scrollTop) => {
      el.scrollTop = was + px
      const at = this.stood = el.scrollTop
      put = Math.abs(at - was) > 1 ? {px: at - was, was, at, until: performance.now() + 500} : null
      requestAnimationFrame(took)
    }
    const took = () => {
      if (!put) return
      if (performance.now() > put.until || this.pinned) { put = null; return }
      const now = el.scrollTop
      if (Math.abs(now - put.was) < Math.abs(now - put.at)) {
        const {px} = put
        put = null
        moves()
        hold(this.held + px)
        seen()
        note()
      } else requestAnimationFrame(took)
    }
    // Following the end, unless a finger has the page: then the end waits
    // for it as well, and is gone to once it is still.
    let hand = false
    const following = () => this.pinned && !hand
    const still = () => {
      clearTimeout(this.stills)
      this.moving = false
      const by = hand
      hand = false
      if (this.pinned) { if (by || this.held) bottom(); return }
      if (!this.held) return
      // Read first: with nothing held the page can be shorter than where it
      // stands, and the browser has moved it up by the time it is asked.
      const px = this.held, was = el.scrollTop
      hold(0)
      scrollFor(px, was)
      this.top = el.scrollTop
      this.below = below()
      seen()
      note()
    }
    // Still is what the browser says (`scrollend`). A finger that stops a
    // fling and lifts says none: then a scroll the same for a while, looked
    // at over frames, as a busy page hears of its scrolls late.
    let touching = false
    const settle = (at, frames) => {
      if (touching || !this.moving) return
      if (el.scrollTop !== at) return moves()
      if (frames) requestAnimationFrame(() => settle(at, frames - 1))
      else still()
    }
    const moves = () => {
      this.moving = true
      clearTimeout(this.stills)
      if (!touching) this.stills = setTimeout(() => settle(el.scrollTop, 4), 250)
    }
    el.addEventListener("scrollend", () => { if (!touching && this.moving) still() })
    // A piece is asked for once at a time; its answer is the page changed.
    const ask = (event) => {
      if (this.asking) return
      this.asking = true
      clearTimeout(this.giveUp)
      // No answer (the link went mid-ask, as it does when the app comes
      // back from the background): looked at again, or an end already in
      // view, which the browser never reports twice, would wait forever.
      this.giveUp = setTimeout(() => { this.asking = false; watch(true) }, 5000)
      this.pushEvent(event, {}, () => {
        clearTimeout(this.giveUp)
        this.asking = false
        // Still near that end (a piece too short to scroll): the next one.
        requestAnimationFrame(() => watch(true))
      })
    }
    // A piece is asked for once either end of the window (`data-earlier`,
    // `data-later`) comes within a screenful or so of being seen: the
    // browser says when (an IntersectionObserver), no scroll is measured.
    // Sixty items can fold into a few lines ("Ran 21 commands…"), so the
    // end can be in view with no scroll at all; that is said too.
    const edges = new IntersectionObserver((seen) => {
      for (const e of seen) if (e.isIntersecting) ask(e.target.hasAttribute("data-earlier") ? "earlier" : "later")
    }, {root: el, rootMargin: "1500px 0px"})
    let watched = []
    const watch = (again) => {
      const now = [...el.querySelectorAll("[data-earlier], [data-later]")]
      if (!again && now.length === watched.length && now.every((x, i) => x === watched[i])) return
      edges.disconnect()
      watched = now
      for (const x of now) edges.observe(x)
    }
    this.edges = edges
    this.rewatch = () => { clearTimeout(this.giveUp); this.asking = false; watch(true) }
    // Away from the end, an arrow over the message box leads back to it; a
    // page that stops short of the end is drawn again on it first.
    // `data-fresh`: something came in below while the reader was away (not
    // a piece they asked for by scrolling), cleared on reaching the end.
    this.fresh = false
    this.mark = () => {
      if (this.pinned) this.fresh = false
      el.toggleAttribute("data-away", !this.pinned)
      el.toggleAttribute("data-fresh", this.fresh)
    }
    const below = () => el.scrollHeight - el.scrollTop - el.clientHeight
    // The way back is in the foot, beside the conversation, not in it.
    const column = el.parentElement
    this.toLatest = (e) => {
      if (!e.target.closest("[data-bottom]")) return
      this.pinned = true
      this.mark()
      if (short()) this.pushEvent("latest", {}, () => { this.pinned = true; this.mark(); bottom() })
      else el.scrollTo({top: el.scrollHeight, behavior: "smooth"})
    }
    column.addEventListener("click", this.toLatest)
    // A hand leaves the end, not the page changing shape under it (a window
    // resized, a bar's height, a view put in another's place): a scroll that
    // comes with the box a size nothing here has dealt with yet is followed
    // to the end.
    // Once a frame, however many scroll events came: a phone sends several a
    // frame, and each measured the page (the probe's reports showed the
    // conversation's own scrolling some 40 ms late a second).
    // Following lets go at the reader's first move up, however small, as a
    // terminal does: judged by a distance from the end, a nudge up still
    // counted as the end and the next words pulled it back down (Brad,
    // 2026-12-22: "it keeps getting pushed down during the tail"). It takes
    // hold again only at the very end, or from the arrow.
    const release = () => {
      if (!this.pinned) return
      this.pinned = false
      this.mark()
      note()
    }
    // Told by the hand itself, before the scroll it makes: while the page
    // grows every frame, the scroll alone reads as the page changing shape.
    el.addEventListener("wheel", e => { if (e.deltaY < 0) release() }, {passive: true})
    let finger = null
    const lifted = e => {
      finger = null
      touching = e.touches?.length > 0
      moves()
    }
    el.addEventListener("touchstart", e => {
      finger = e.touches[0]?.clientY ?? null
      touching = true
      hand = !anchored
      moves()
      // A message taken off the page under the finger still hears it lift,
      // but the page around it does not.
      for (const end of ["touchend", "touchcancel"]) e.target.addEventListener(end, lifted, {passive: true, once: true})
    }, {passive: true})
    el.addEventListener("touchmove", e => {
      const y = e.touches[0]?.clientY
      if (finger != null && y != null && y > finger + 2) release()
      finger = y ?? finger
    }, {passive: true})
    for (const end of ["touchend", "touchcancel"]) el.addEventListener(end, lifted, {passive: true})
    this.keyed = e => {
      if (e.target.closest?.("input, textarea, select, [contenteditable]")) return
      if (["ArrowUp", "PageUp", "Home"].includes(e.key) || (e.key === " " && e.shiftKey)) release()
    }
    document.addEventListener("keydown", this.keyed)
    // The top asked for in the app (the status bar tapped, the bar tapped
    // twice): let go before it moves, or output arriving takes it back.
    el.addEventListener("shell:top", release)
    let scrolled = false
    const onScroll = () => {
      scrolled = false
      const was = this.shape
      const back = !this.pinned && reached()
      seen()
      this.top = el.scrollTop
      if (was !== this.shape && following()) return bottom()
      const left = below()
      this.below = left
      if (short()) this.pinned = false
      else if (!this.pinned && (left < 2 || back)) {
        this.pinned = true
        if (left >= 2 && !hand) bottom()
      }
      this.mark()
      // Measured after a change and before it is kept, the item would be
      // where the change left it: it is noted again once that is done.
      if (!queued) note()
    }
    // A reader opening a long message wants its start, even when the
    // conversation had been following the end. Measure before the resize
    // observer mistakes this action for new output.
    this.readTurn = async event => {
      const control = event.target.closest("[data-turn-excerpt] summary, [data-collapse-turn]")
      if (!control) return
      event.preventDefault()
      const details = control.parentElement
      if (!details.open && !await loadTurn(details)) return
      if (!el.contains(details)) return
      const card = details.closest("[data-turn-card]")
      // Don't take someone back to a message they left while it loaded.
      const top = offset(card) - el.scrollTop
      if (top + card.offsetHeight < 0 || top > el.clientHeight) return
      details.open = !details.open
      labelTurn(details, details.open ? "Show less" : null)
      details.querySelector("[data-full-text]").textContent = details.open ? turnText.get(details) : ""
      if (control.hasAttribute("data-collapse-turn")) details.querySelector("summary").focus({preventScroll: true})
      card.scrollIntoView({block: card.offsetHeight > el.clientHeight ? "start" : "nearest"})
      seen()
      onScroll()
    }
    el.addEventListener("click", this.readTurn)
    el.addEventListener("scroll", () => {
      this.stood = el.scrollTop
      took()
      moves()
      // Up from where it was (a scrollbar dragged, anything the hand did
      // that sent no event above), told at once: by the next frame output
      // may have taken it back to the end. A bounce past the end settling
      // back is not a move up: measured from the end at most. Only a scroll
      // with the page its known shape counts.
      const top = el.scrollTop
      if (this.pinned && el.clientHeight + "/" + el.scrollHeight === this.shape &&
          top < Math.min(this.top ?? top, el.scrollHeight - el.clientHeight) - 1) release()
      if (!scrolled) { scrolled = true; requestAnimationFrame(onScroll) }
    }, {passive: true})
    // Where the reader is, measured again, as a scroll would: on coming back
    // into view, and once the page is drawn again after the link came back.
    // Out of view a page draws no frames, so what changed meanwhile (the
    // server's newest window, drawn again on reconnecting) was never
    // measured: the conversation came back half way up with no way down.
    this.sync = onScroll
    this.shown = () => { if (document.visibilityState === "visible") onScroll() }
    document.addEventListener("visibilitychange", this.shown)
    // Once a frame at most: output arrives a few words at a time, and
    // measuring the page for each change kept a phone busy (and hot) while
    // an agent wrote.
    const follow = () => {
      queued = false
      // A change that left the page its height (a clock ticking on the
      // working line, a count) moves nothing: snapped to the end on each
      // tick, a hand scrolling slowly near the end jittered, and lost its
      // rubber band.
      // A reader's place is still kept: a piece put above and as much taken
      // off below can leave the height as it was.
      if (el.clientHeight + "/" + el.scrollHeight === this.shape) {
        if (!following()) { keep(); note() }
        return
      }
      if (!this.pinned && this.top != null && el.scrollTop > this.top + 1 && reached()) { this.pinned = true; this.mark() }
      if (following()) bottom()
      else {
        const was = this.below ?? below()
        keep()
        if (!this.pinned && !this.asking && !this.fresh && below() > was + 8) { this.fresh = true; this.mark() }
      }
      this.below = below()
      seen()
      note()
    }
    this.observer = new MutationObserver(() => {
      // At once, not next frame: a phone could draw the page between, a
      // piece's height from its place.
      if (!anchored && !following()) { keep(); note() }
      if (!queued) { queued = true; requestAnimationFrame(() => { follow(); watch() }) }
    })
    this.observer.observe(el, {childList: true, subtree: true, characterData: true})
    // An image that finishes loading makes the page taller.
    el.addEventListener("load", () => {
      if (following()) bottom()
      else { keep(); note() }
    }, true)
    // A keyboard coming up, a window resized, or the message box under the
    // conversation growing a line makes the conversation shorter: it keeps
    // to the end at once, never gliding, so nothing bobs with the box.
    // So does what is in it changing height with no change to the page a
    // script could see (a picture loading or failing, a line that shows
    // once it has lasted a second): watched by its size, so the shape a
    // scroll is told apart by is always the real one. Unseen, the next
    // swipe up read as the page changing shape and went back to the end.
    this.sized = new ResizeObserver(() => {
      if (following()) bottom()
      else { keep(); note() }
      seen()
    })
    this.sized.observe(el)
    if (el.firstElementChild) this.sized.observe(el.firstElementChild)
    this.handleEvent("sent", () => { if (this.pinned) bottom() })
    // Opened at one message's own address: show that one, not the newest.
    this.handleEvent("at", ({id}) => {
      const item = document.getElementById(id)
      // Away only if showing it took the reader from the end: a rewind
      // asked about in view moves nothing, and kept Send an arrow.
      if (!item) return
      item.scrollIntoView({block: "nearest"})
      this.pinned = below() < 120 && !short()
      this.top = this.el.scrollTop
      this.mark()
      note()
    })
    bottom()
    watch()
  },
  // When delivery moves an open report into the transcript, WebKit can
  // follow the queue left behind it to the end. Keep the line being read
  // across that move. Other changes still get normal scroll anchoring.
  beforeUpdate() {
    if (this.pinned) return
    const queue = this.el.querySelector("#queue")
    if (!queue) return
    for (const report of queue.querySelectorAll("[data-turn-excerpt] details[open]")) {
      const box = report.getBoundingClientRect()
      const view = this.el.getBoundingClientRect()
      if (box.bottom > view.top && box.top < view.bottom) {
        this.reading = [report, box.top]
        break
      }
    }
  },
  updated() {
    this.mark()
    if (!this.reading) return
    const [report, top] = this.reading
    this.reading = null
    if (report.closest("#items")) {
      const moved = report.getBoundingClientRect().top - top
      if (moved) this.el.scrollTop += moved
    }
  },
  // Back after the link went: the page was drawn again from the server's
  // newest window, and what an ask was waiting for will not come.
  reconnected() { this.rewatch(); requestAnimationFrame(this.sync) },
  destroyed() {
    document.removeEventListener("visibilitychange", this.shown)
    document.removeEventListener("keydown", this.keyed)
    this.el.removeEventListener("click", this.readTurn)
    this.observer.disconnect()
    this.sized.disconnect()
    this.edges.disconnect()
    this.el.parentElement?.removeEventListener("click", this.toLatest)
    clearTimeout(this.giveUp)
    clearTimeout(this.stills)
  }
}

// NOTHING ON THE PAGE IS DRAGGED INTO THE PAGE. Under a finger a held
// picture or link is lifted by the system as something to drag, and the
// message box then offers to take it: a hold is for looking, not for
// carrying, so on a touch screen the page starts no drag at all. With a
// mouse a picture can still be dragged out to the desktop, but while it is
// over the page nothing lights up to take it, and it cannot be dropped here.
//
// The page's own drag is told by a mark it carries, not by a flag kept
// between events: a drag whose end never came (a picture pressed open in
// the Mac app's Quick Look mid-drag) left the flag up, and from then on
// every file dropped from the Finder was thrown away (Brad, 2026-12-10:
// "Drag and Drop ... now it doesn't work at all").
const OWN = "application/x-loopyard-own"
addEventListener("dragstart", e => {
  if (matchMedia("(pointer: coarse)").matches) e.preventDefault()
  else e.dataTransfer?.setData(OWN, "1")
}, true)
for (const kind of ["dragenter", "dragover", "drop"])
  addEventListener(kind, e => {
    if ([...(e.dataTransfer?.types || [])].includes(OWN)) e.stopImmediatePropagation()
  }, true)

// FILES DROPPED ON AN AGENT in the left column go into that agent's message
// box, and its page opens. Into the box itself where it is on this page;
// otherwise into the agent's tray (below), added to what it holds, and only
// once they are in it does the page go there, as a press on the row does:
// the box starts from the tray. (2026-12-22: the page went at once with the
// files in a page variable, so a second drop replaced the first. Then it
// stayed where it was: "it attached, but it didn't switch to Bugs",
// 2026-12-23.)
const toAgent = (agent, files) => {
  const here = document.querySelector(`#composer[data-agent="${CSS.escape(agent)}"]`)
  if (here) here.dispatchEvent(new CustomEvent("loopyard:files", {detail: files}))
  else return tray.add(agent, files)
}
// The agent the last drop opened, so more on its row before it is up
// does not open it again.
let went = {agent: null, at: 0}
// Files dropped on an agent are followed by words about them: its message
// box takes the keys as it comes up. Said where every page of the app can
// read it, since in the app the row is in a pane of its own and the box in
// another. For a moment only, and once: a visit later is only a visit.
const NEXT = "loopyard:type-next"
const typeNext = agent => {
  try { localStorage.setItem(NEXT, JSON.stringify({agent, at: Date.now()})) } catch (_) {}
}
const typesNext = agent => {
  try {
    const next = JSON.parse(localStorage.getItem(NEXT) || "null")
    if (next?.agent !== agent) return false
    localStorage.removeItem(NEXT)
    return Date.now() - next.at < 10000
  } catch (_) { return false }
}
const dropRow = e => e.target.closest?.("[data-drop-agent]")
const withFiles = e => [...(e.dataTransfer?.types || [])].includes("Files")
// A file let go anywhere that does not take one is nothing: the browser,
// and the app's web views, otherwise opened the file in the page's place.
const takesFiles = e => dropRow(e) || e.target.closest?.("[phx-drop-target]")
addEventListener("dragover", e => {
  if (!withFiles(e)) return
  e.preventDefault()
  const row = dropRow(e)
  if (!takesFiles(e)) e.dataTransfer.dropEffect = "none"
  if (!row) return
  e.dataTransfer.dropEffect = "copy"
  row.toggleAttribute("data-over", true)
})
// Lit only while the files are over it: leaving for one of its own parts
// is not leaving.
addEventListener("dragleave", e => {
  const row = dropRow(e)
  if (row && !row.contains(e.relatedTarget)) row.removeAttribute("data-over")
})
addEventListener("drop", e => {
  if (!withFiles(e)) return
  e.preventDefault()
  for (const lit of document.querySelectorAll("[data-drop-agent][data-over]")) lit.removeAttribute("data-over")
  const row = dropRow(e)
  if (!row) return
  const files = [...e.dataTransfer.files], agent = row.dataset.dropAgent
  if (!files.length) return
  // The app's sidebar is a page of its own beside the main one, sharing its
  // tray. An agent open there, or on its way, may have its box up already:
  // the files go to the main page over the app's bus. Too big for the bus:
  // into the tray from here.
  const beside = document.documentElement.classList.contains("shell-pane-sidebar") && window.shellBus
  const open = row.hasAttribute("aria-current")
  const going = went.agent === agent && Date.now() - went.at < 5000
  if (beside && (open || going))
    return window.shellBus.post("main", "files", {agent, files}).catch(() => tray.add(agent, files))
  const kept = beside ? tray.add(agent, files) : toAgent(agent, files)
  if (open || going) return
  went = {agent, at: Date.now()}
  // The row may have been drawn again meanwhile.
  Promise.resolve(kept).then(() => {
    const now = row.isConnected ? row : document.querySelector(`[data-drop-agent="${CSS.escape(agent)}"]`)
    // Dropped on another agent since: that one is where the page goes.
    if (went.agent !== agent) return
    typeNext(agent)
    now?.click()
  })
})
// Files dropped on a row in the sidebar beside this page (above).
onMessage("files", detail => {
  if (detail?.agent && detail.files?.length) toAgent(detail.agent, detail.files)
})

// How long Claude has been at its turn, from when it began (data-since, ms),
// counted up each second: "12s", "4:05", "1:02:09".
Hooks.Elapsed = {
  mounted() { this.tick(); this.timer = setInterval(() => this.tick(), 1000) },
  updated() { this.tick() },
  destroyed() { clearInterval(this.timer) },
  ms() { return Date.now() - Number(this.el.dataset.since) },
  tick() {
    const s = Math.max(0, Math.floor(this.ms() / 1000))
    const pad = (n) => String(n).padStart(2, "0")
    const h = Math.floor(s / 3600), m = Math.floor(s / 60) % 60
    this.el.textContent = s < 60 ? `${s}s` : h > 0 ? `${h}:${pad(m)}:${pad(s % 60)}` : `${m}:${pad(s % 60)}`
  }
}
// This agent's page is being used, said now and then while it is: a page
// only left open is not (`Loopyard.Alerts.seen/2`).
Hooks.Seen = {
  mounted() {
    this.used = () => {
      if (Date.now() - (this.at || 0) < 20_000) return
      this.at = Date.now()
      this.pushEvent("seen", {})
    }
    this.kinds = ["pointerdown", "keydown", "wheel", "touchstart"]
    for (const kind of this.kinds) addEventListener(kind, this.used, {passive: true, capture: true})
    // A phone locked or put away, another tab in front: not here now.
    this.turned = () => {
      this.at = 0
      if (document.visibilityState === "visible") this.used()
      else this.pushEvent("left", {})
    }
    document.addEventListener("visibilitychange", this.turned)
  },
  // A stop of the server forgets who was here.
  reconnected() { this.at = 0 },
  destroyed() {
    for (const kind of this.kinds) removeEventListener(kind, this.used, {capture: true})
    document.removeEventListener("visibilitychange", this.turned)
  }
}
// The other way: how long something is still waited for (data-until, ms).
Hooks.Countdown = {...Hooks.Elapsed, ms() { return Number(this.el.dataset.until) - Date.now() }}

// Files given to a message and not yet sent, kept in the browser (IndexedDB,
// which holds File objects as they are) by agent: a page reloaded (a new
// version of the app, a crash, a closed tab) gives them back to the box.
// One change at a time, in the order asked: a read in the middle of
// another's write gave a box that missed a file just added.
const tray = {
  db: null,
  chain: Promise.resolve(),
  turn(f) { return (this.chain = this.chain.then(f, f)) },
  put(agent, files) { return this.turn(() => this.write(agent, files)) },
  get(agent) { return this.turn(() => this.read(agent)) },
  // Added to what the tray holds for the agent, never over it.
  add(agent, files) {
    return this.turn(async () => {
      const kept = await this.read(agent)
      await this.write(agent, [...kept, ...files.filter(f => !kept.includes(f))])
    })
  },
  open() {
    return this.db ||= new Promise((ok, no) => {
      const r = indexedDB.open("loopyard-tray", 1)
      r.onupgradeneeded = () => r.result.createObjectStore("files")
      r.onsuccess = () => ok(r.result)
      r.onerror = () => no(r.error)
    })
  },
  // Kept, or if they cannot be (a file that can no longer be read, no
  // room), forgotten: never left as they were before, which gave a file
  // taken off back to the box at the next load.
  async write(agent, files) {
    try {
      const db = await this.open()
      const write = f => new Promise(ok => {
        const t = db.transaction("files", "readwrite")
        f(t.objectStore("files"))
        t.oncomplete = () => ok(true)
        t.onerror = t.onabort = () => ok(false)
      })
      const kept = files.length && await write(s => s.put(files, agent)).catch(() => false)
      if (!kept) await write(s => s.delete(agent))
      // Marked in the left column, as words not sent are.
      filesWait(agent, !!kept)
    } catch (_) {}
  },
  async read(agent) {
    try {
      const db = await this.open()
      const kept = await new Promise(ok => {
        const r = db.transaction("files").objectStore("files").get(agent)
        r.onsuccess = () => ok(r.result || [])
        r.onerror = () => ok([])
      })
      // Copies with their bytes in memory, made before anything else is
      // written: WebKit cannot read a file it gave back once the entry it
      // came from is written again, so one more file dropped as the box
      // started made every one before it "cannot be read", and it was left
      // out. One that cannot be read now is given back as it is, for the box
      // to say so.
      return await Promise.all(kept.map(async f => {
        const bytes = await canRead(f)
        return bytes ? new File([bytes], f.name, {type: f.type, lastModified: f.lastModified}) : f
      }))
    } catch (_) { return [] }
  }
}

// Files sorted into those that can still be read and those that cannot. A
// file kept across a restart of the app can have lost what it holds, and
// so can one given straight from another app: it drew as a broken picture,
// never went up (LiveView's reader has no word for a failed read, so the
// upload waits for good), held the message waiting, and came back at every
// load (2026-12-15, the Design agent 2026-12-22).
// Read whole: WebKit can give back a file whose first byte reads and whose
// rest is gone (an app updated or restarted), or one with nothing in it.
const canRead = f => f.size > 0
  ? f.arrayBuffer().then(b => b.byteLength === f.size && b, () => false)
  : Promise.resolve(false)
// The third list: a copy of each good one (LiveView skips a file it already
// took on this input, though the process that took it is gone), made from
// the bytes just read. A copy of the file itself only points at it: one
// kept in the tray read whole here and then failed when LiveView read it
// (WebKitBlobResource).
const sift = async files => {
  const read = await Promise.all(files.map(canRead))
  const good = files.filter((_, i) => read[i])
  const copies = read.filter(Boolean).map((b, i) => new File([b], good[i].name, {type: good[i].type, lastModified: good[i].lastModified}))
  return [good, files.filter((_, i) => !read[i]), copies]
}

// The message box: grows with its text, sends on Enter where there is a real
// keyboard, keeps an unsent draft, and never clears text it could not send.
Hooks.Composer = {
  mounted() {
    const form = this.el
    const box = form.querySelector("textarea")
    const agent = form.dataset.agent
    const key = "draft:" + agent
    // From here this hook has the box; before, `beforeJoined` (outbox.js).
    form.joined = true
    this.commands = commandPicker(this, form, box)
    // Those the app's Attach sheet gave the server are marked too.
    this.attached = () => filesWait(form.dataset.agent, !!form.querySelector('[id^="attached-"]'), "attached")
    this.attached()
    // An empty box is one line, by its own CSS, and is not measured: iOS
    // counts the placeholder in what it measures, and a box measured while
    // the page was moving (the keys going) was left several lines tall.
    // Where the browser sizes a box to its text itself (`field-sizing`,
    // app.css) nothing here measures it; elsewhere it is measured.
    const fits = CSS.supports?.("field-sizing", "content")
    const size = () => {
      if (fits) return
      if (box.value === "") box.style.height = ""
      else {
        box.style.height = "auto"
        box.style.height = Math.min(box.scrollHeight, 256) + "px"
      }
    }
    // A box that changes width wraps its text again.
    let width = box.clientWidth
    this.boxSized = new ResizeObserver(() => {
      if (box.clientWidth !== width) { width = box.clientWidth; size() }
    })
    if (!fits) this.boxSized.observe(box)
    // What was typed while the page was still being joined stays.
    try { box.value ||= localStorage.getItem(key) || "" } catch (_) {}
    this.commands.updated()
    size()

    box.addEventListener("input", () => {
      size()
      try { localStorage.setItem(key, box.value) } catch (_) {}
      draftsChanged()
    })

    box.addEventListener("keydown", (e) => {
      const touch = window.matchMedia("(pointer: coarse)").matches
      if (e.key === "Enter" && !e.shiftKey && !e.isComposing && !touch) {
        e.preventDefault()
        form.requestSubmit()
      }
    })

    // Every file given to this message, kept here until it is sent: the
    // server holds a file only while this page's process lives, and a
    // reconnect (a restart, a dropped link) lost them. Given again then.
    // The tray is where they are kept: the box starts from what it holds
    // (a visit before, a drop on this agent's row), and every change to
    // the box goes through one line (`queue`), in order, so a file given
    // while the box was still reading the tray, or while the server's new
    // page process was being given the rest (`fresh`), is added to them,
    // never written over (2026-12-22: "the files don't accumulate").
    this.held = []
    let line = Promise.resolve()
    const queue = f => (line = line.then(f).catch(e => console.error(e)))
    // Messages waiting to go (outbox.js), oldest first, each with its files.
    // Those of the one going are in `held` with the box's own, but stay in
    // their own tray until it has gone.
    this.out = outbox.all(agent).map(item => ({...item, files: []}))
    const waiting = item => agent + "#" + item.stamp
    const boxFiles = () => this.held.filter(f => !this.flying?.files.includes(f))
    const keep = () => queue(() => tray.put(agent, boxFiles()))
    queue(async () => {
      const kept = await tray.get(agent)
      this.held = [...kept, ...this.held.filter(f => !kept.includes(f))]
      for (const item of outbox.all(agent)) {
        const mine = item.files && this.out.find(i => i.stamp === item.stamp)
        if (mine) mine.files = await tray.get(waiting(mine))
      }
      // One that was on its way when the page went (a reload, a crash). It
      // may have gone: sent again with its stamp, and the server sends a
      // stamp once.
      let was = null
      try { was = JSON.parse(localStorage.getItem("sending:" + agent) || "null") } catch (_) {}
      if (was?.stamp && !this.sending && !this.out.some(i => i.stamp === was.stamp)) {
        const item = {...was, files: this.held, attached: [], left: true, all: true}
        this.held = []
        await this.wait(item, true)
        keep()
      }
      try { if (!this.sending) localStorage.removeItem("sending:" + agent) } catch (_) {}
    })
    // Up to the server only once its page process is ready (`fresh`), which
    // gives it every file held: given sooner, while the page was still being
    // joined, the upload threw and the same files went up twice.
    this.joined = false
    const push = (event, payload) => {
      try { this.pushEvent(event, payload) } catch (_) {}
    }
    // A file taken off a message on its way: LiveView, holding the send back
    // until its files were up, drops the send altogether when the last one
    // goes. Sent again then, with its stamp (the server sends a stamp once).
    this.release = () => setTimeout(() => {
      if (this.gone || !this.sending || form.classList.contains("phx-submit-loading")) return
      const item = this.sending
      this.sending = null
      go(item)
    }, 500)
    // A file that cannot be read is left out, and the box says so in a
    // line: never a tile that waits for good.
    this.leftOut = bad => {
      if (!bad.length || this.gone) return
      const pictures = bad.filter(f => f.type?.startsWith("image/")).length
      push("files_left_out", {pictures, files: bad.length - pictures})
    }
    this.give = files => queue(async () => {
      const [good, bad] = await sift([...files])
      if (this.gone) return
      this.leftOut(bad)
      const added = good.filter(f => !this.held.includes(f))
      if (!added.length) return
      this.held.push(...added)
      await tray.put(agent, boxFiles())
      if (this.joined) try { this.upload("files", added) } catch (e) { console.error(e) }
    })
    // Picked with the +: LiveView has them already. One that cannot be read
    // is taken back off (its ref is known by the time it has been read).
    form.addEventListener("change", e => {
      const input = e.target
      if (input.type === "file" && input.files?.length) {
        const picked = [...input.files]
        queue(() => {
          for (const f of picked) if (!this.held.includes(f)) this.held.push(f)
          return tray.put(agent, boxFiles())
        })
        sift(picked).then(([, bad]) => {
          if (!bad.length || this.gone) return
          this.held = this.held.filter(f => !bad.includes(f))
          for (const f of bad) if (f._phxRef != null) push("drop_file", {ref: f._phxRef})
          keep()
          this.leftOut(bad)
        })
      }
    }, true)
    // Quick Look can read the original before its upload finishes. Let the
    // link or HTML popover handle the click everywhere else.
    form.addEventListener("click", e => {
      const ref = e.target.closest("[data-preview-ref]")?.dataset.previewRef
      if (!ref || e.defaultPrevented || typeof window.shellPreview !== "function") return
      const file = this.held.find(f => f._phxRef === ref)
      if (file && window.shellPreview(file)) e.preventDefault()
    })
    // A file taken off with its ✕ is let go here too, or the next reconnect
    // (`fresh`) gave it to the server again and it came back. Known by the
    // upload's own ref, not its name: a pasted picture has no name, and two
    // can share one.
    // By name too, where no file held here has that ref (a copy made since
    // it went up): a file taken off is gone from the tray, whatever else.
    form.addEventListener("click", e => {
      const button = e.target.closest("[data-drop-ref]")
      const ref = button?.dataset.dropRef
      if (!ref) return
      const by = this.held.findIndex(f => f._phxRef === ref)
      const i = by >= 0 ? by : this.held.findIndex(f => f.name === button.dataset.dropName)
      const [off] = i >= 0 ? this.held.splice(i, 1) : []
      if (off) dropUpload(off)
      if (off && this.sending) this.sending.files = this.sending.files.filter(f => f !== off)
      keep()
      // The file a message stopped on: taken off, the message goes without it.
      if (this.stalled) {
        const stalled = this.stalled
        stalled.refs = stalled.refs.filter(r => r !== ref)
        if (!stalled.refs.length) this.resume(true)
      } else if (this.sending) this.release()
    })
    // The server's page process is new (this page's first, or one after a
    // restart) and holds no files: give it every file held here, or kept
    // from a page before this one, and send what was owed.
    // A server running other code than this page (it was updated): the page
    // loads again, whole, rather than run old scripts against new pages.
    // Nothing is lost: the words are the draft, the files are in the tray,
    // and a message on its way is kept with its stamp (below).
    this.handleEvent("fresh", async ({build}) => {
      this.linkLost()
      const mine = document.querySelector("script[phx-track-static]")?.getAttribute("src")
      if (build && mine && build !== mine) { location.reload(); return }
      await queue(async () => {
        // Every file is read again: one can stop being readable while the
        // page is open (the app updated under it).
        const [, bad, copies] = await sift(this.held)
        if (this.gone) return
        this.held = copies
        this.joined = this.wasUp = true
        // Written either way: a tray that held only files that cannot be read is emptied.
        await tray.put(agent, boxFiles())
        if (this.held.length) {
          try { this.upload("files", this.held) } catch (e) { console.error(e) }
        }
        this.leftOut(bad)
      })
      if (this.gone) return
      this.arrived()
      this.offline(false)
      setTimeout(pump, 300)
    })

    // Up, and the server's page process has said it is ready.
    const ready = () => this.joined && window.liveSocket.isConnected()
    // The one submit that is the page's own, not a press on Send.
    const go = item => {
      this.going = item
      try { form.requestSubmit() } finally { this.going = null }
    }
    // The oldest message waiting goes, once nothing else is on its way: its
    // files first, then its words. The next goes when it is answered for.
    const pump = () => queue(async () => {
      if (this.gone || !ready() || this.sending || this.flying || !this.out.length) return
      const item = this.flying = this.out[0]
      label()
      if (item.files.length) {
        const [, bad, copies] = await sift(item.files)
        if (this.gone || this.flying !== item) return
        this.leftOut(bad)
        item.files = copies
        this.held.push(...copies)
        if (copies.length) {
          try { this.upload("files", copies) } catch (e) { console.error(e) }
          for (let i = 0; i < 50 && copies.some(f => f._phxRef == null); i++) await new Promise(r => setTimeout(r, 100))
        }
      }
      if (this.gone || this.flying !== item || !ready()) return
      item.left = true
      outbox.put(agent, item)
      go(item)
    })
    // Kept to go later: its card in the conversation, its words and files
    // where a reload finds them.
    this.wait = async (item, first = false) => {
      first ? this.out.unshift(item) : this.out.push(item)
      const kept = outbox.put(agent, item, first)
      draftsChanged()
      if (!echoes.has(item.stamp)) echo(item)
      label()
      if (item.files.length) await tray.put(waiting(item), item.files)
      return kept
    }
    // Answered for, or taken back: forgotten here.
    const done = item => {
      if (!item) return
      if (this.flying === item) this.flying = null
      const at = this.out.indexOf(item)
      if (at < 0) return
      this.out.splice(at, 1)
      outbox.remove(agent, item.stamp)
      draftsChanged()
      queue(() => tray.put(waiting(item), []))
    }
    // What each waiting card says, and whether it can still be taken back:
    // one that has left may have arrived.
    const label = () => {
      const up = ready()
      for (const item of this.out) {
        const card = echoes.get(item.stamp)
        if (!card) continue
        const going = item === this.flying
        card.querySelector("[data-send-state]").textContent = going ? "Sending" :
          !up ? (item.left || !this.wasUp ? "Waiting for connection" : "Offline. Sends when you're back") : "Sends next"
        card.querySelector("[data-send-edit]").hidden = going || item.left
      }
    }
    // Back into the box, over anything typed there since.
    this.takeBack = stamp => {
      const item = this.out.find(i => i.stamp === stamp)
      if (!item || item === this.flying || item.left) return
      done(item)
      unecho(stamp)
      box.value = item.text + (box.value.trim() ? "\n\n" + box.value : "")
      box.dispatchEvent(new Event("input", {bubbles: true}))
      if (item.files.length) {
        for (const f of item.files) tile(f._phxRef)?.removeAttribute("hidden")
        this.give(item.files)
      }
      box.focus({preventScroll: true})
      box.setSelectionRange(item.text.length, item.text.length)
    }
    const tile = ref => ref == null ? null : form.querySelector(`[data-ref="${CSS.escape(ref)}"]`)
    // The link went. One on its way waits again, first in line, with the
    // files it had; the box's own stay the box's.
    this.linkLost = () => {
      this.joined = false
      this.unstall()
      const item = this.sending || this.flying
      this.sending = this.flying = null
      if (item) {
        this.held = this.held.filter(f => !item.files.includes(f))
        if (this.out.includes(item)) outbox.put(agent, item)
        else {
          item.left = true
          item.all = false
          this.wait(item, true)
          keep()
        }
        try { localStorage.removeItem("sending:" + agent) } catch (_) {}
      }
      label()
    }
    this.closed = window.liveSocket.socket.onClose(() => { if (!this.gone) this.linkLost() })
    // Said in the box after a moment: a link that comes straight back is
    // nothing to tell.
    this.offline = on => {
      clearTimeout(this.offlineSoon)
      const word = form.querySelector("[data-offline]")
      if (!on) word.hidden = true
      else this.offlineSoon = setTimeout(() => { word.hidden = false }, 2000)
    }

    // LiveView may serialize the form later, after an upload finishes.
    // Freeze the submitted words and stamp while the next draft is editable.
    form.addEventListener("formdata", e => {
      if (!this.sending) return
      e.formData.set("text", this.sending.text)
      e.formData.set("stamp", this.sending.stamp)
      e.formData.set("command", this.sending.command || "")
      // One that waited takes its own files, not those in the box by now.
      e.formData.set("only", this.sending.all ? "" : JSON.stringify(
        [...this.sending.files.map(f => f._phxRef), ...this.sending.attached.map(ref => "attached:" + ref)]))
    })

    // Show the turn immediately. The server acknowledges storage before
    // broadcasting the transcript, so reconcile by stamp, never by text.
    const outgoing = document.getElementById("outgoing")
    const conversation = document.getElementById("conversation")
    const echoes = new Map()
    const reconcile = () => {
      for (const [stamp, card] of echoes) {
        if (conversation.querySelector(`[data-turn-stamp="${CSS.escape(stamp)}"]`)) {
          card.remove()
          echoes.delete(stamp)
          // Sent by another page with this agent open.
          const item = this.out.find(i => i.stamp === stamp)
          if (item && item !== this.flying) done(item)
        }
      }
      if (!echoes.size) observer.disconnect()
    }
    const observer = new MutationObserver(reconcile)
    this.clearEchoes = () => {
      observer.disconnect()
      for (const card of echoes.values()) card.remove()
      echoes.clear()
    }
    // Its files stopped coming up: the card says so, with the message kept
    // (here and in `sending:`), to try again or to send without them. The
    // send itself is still on its way (LiveView holds it back until the
    // files are up, or the server waits for them): taking the files off
    // lets it go.
    const stalledCard = (stamp, stalled) => {
      const card = echoes.get(stamp)
      if (!card) return
      const count = stalled?.refs.length || 0
      const what = stalled?.pictures ? (count > 1 ? "pictures" : "picture") : (count > 1 ? "files" : "file")
      card.querySelector("[data-send-state]").hidden = !!stalled
      card.querySelector("[data-stalled-words]").textContent = "Couldn't send the " + what
      card.querySelector("[data-send-without]").textContent = count > 1 ? "Send without them" : "Send without it"
      card.querySelector("[data-send-stalled]").hidden = !stalled
    }
    this.unstall = () => {
      if (this.stalled) stalledCard(this.stalled.stamp, null)
      this.stalled = null
    }
    this.stall = (stamp, refs, pictures) => {
      if (!this.sending || this.sending.stamp !== stamp || !refs.length) return
      this.stalled = {stamp, refs, pictures, at: howFar(this.sending.files)?.at}
      stalledCard(stamp, this.stalled)
    }
    this.handleEvent("send_stalled", ({stamp, refs, pictures}) => this.stall(stamp, refs || [], pictures))
    // Watched here too: a file whose read never answers, or whose upload
    // errored, never moves again, and LiveView holds the send back for it
    // without a word to anyone. Each file's progress is on its tile.
    const stallMs = Number(form.dataset.uploadStall) || 30000
    let moved = {at: 0, seen: ""}
    this.watch = setInterval(() => {
      if (!this.sending) {
        moved = {at: 0, seen: ""}
        // Its files go on by themselves while the page waits for its link.
        const next = this.out[0], far = !ready() && next?.files.length && howFar(next.files)
        const line = far && echoes.get(next.stamp)?.querySelector("[data-send-state]")
        if (line) line.textContent = `Waiting for connection, ${Math.min(99, Math.floor(far.at / far.size * 100))}% sent`
        return
      }
      const far = howFar(this.sending.files)
      const line = far && echoes.get(this.sending.stamp)?.querySelector("[data-send-state]")
      if (line) line.textContent = "Sending, " + words(far)
      if (this.stalled) {
        // On its way again by itself.
        if (far && far.at > this.stalled.at) this.unstall()
        moved = {at: 0, seen: ""}
        return
      }
      const coming = [...form.querySelectorAll("[data-upload-entry]")]
        .filter(t => !t.hidden && t.offsetParent !== null && Number(t.dataset.progress) < 100)
      const seen = coming.map(t => t.dataset.ref + ":" + t.dataset.progress).join() + ":" + far?.at
      const now = Date.now()
      if (!coming.length || seen !== moved.seen || !moved.at) { moved = {at: now, seen}; return }
      if (now - moved.at >= stallMs)
        this.stall(this.sending.stamp, coming.map(t => t.dataset.ref), coming.every(t => t.hasAttribute("data-picture")))
    }, Math.min(1000, Math.max(100, stallMs / 4)))
    // Try again: copies of the files that stopped, read first (one that
    // cannot be read is left out, said in a line), given before the old
    // ones are taken off so the message waits for them. Without: taken off.
    this.resume = async without => {
      const stalled = this.stalled
      if (!stalled) return
      this.stalled = null
      stalledCard(stalled.stamp, null)
      const stuck = this.held.filter(f => stalled.refs.includes(f._phxRef))
      // What came is kept: it goes on from there.
      if (!without && howFar(stuck)) return hurry(stuck)
      stuck.forEach(dropUpload)
      const mine = this.sending?.files.some(f => stuck.includes(f))
      this.held = this.held.filter(f => !stuck.includes(f))
      if (mine) this.sending.files = this.sending.files.filter(f => !stuck.includes(f))
      if (!without) {
        const [, bad, copies] = await sift(stuck)
        if (this.gone) return
        this.held.push(...copies)
        if (mine) this.sending?.files.push(...copies)
        this.leftOut(bad)
        if (copies.length) {
          try { this.upload("files", copies) } catch (e) { console.error(e) }
          // The server has them once their tiles are drawn.
          const drawn = () => copies.every(f => f._phxRef != null && form.querySelector(`[data-ref="${CSS.escape(f._phxRef)}"]`))
          for (let i = 0; i < 50 && !drawn(); i++) await new Promise(r => setTimeout(r, 100))
        }
      }
      keep()
      for (const ref of stalled.refs) {
        form.querySelector(`[data-ref="${CSS.escape(ref)}"]`)?.setAttribute("hidden", "")
        push("drop_file", {ref})
      }
      this.release()
    }
    this.stalledClick = e => {
      if (e.target.closest("[data-send-edit]")) this.takeBack(e.target.closest("[data-outgoing]").dataset.outgoing)
      else if (e.target.closest("[data-send-retry]")) this.resume(false)
      else if (e.target.closest("[data-send-without]")) this.resume(true)
    }
    outgoing?.addEventListener("click", this.stalledClick)
    const echo = ({stamp, text, files}) => {
      echoes.get(stamp)?.remove()
      echoes.delete(stamp)
      const count = files ? files.length : form.querySelectorAll("[data-attachment]:not([hidden])").length
      if (!text.trim() && !count) return
      const card = outgoingCard({stamp, text, files: count})
      if (!card) return
      if (count) card.querySelector("[data-send-state]").textContent =
        count === 1 ? "Sending attachment…" : "Sending attachments…"
      echoes.set(stamp, card)
      observer.observe(conversation, {childList: true, subtree: true})
      reconcile()
    }
    const unecho = stamp => {
      echoes.get(stamp)?.remove()
      echoes.delete(stamp)
    }
    // Those from before this page, or from before it was joined.
    for (const card of outgoing?.querySelectorAll("[data-outgoing]") || []) card.remove()
    for (const item of outbox.all(agent)) echo({...item, files: {length: item.files}})
    label()
    this.handleEvent("command_refused", () => {
      const pending = this.sending
      if (!pending?.command) return
      this.sending = null
      done(pending)
      unecho(pending.stamp)
      try { localStorage.removeItem("sending:" + form.dataset.agent) } catch (_) {}
      form.querySelector("[data-stamp]").value = ""
      this.commands.refused(pending.text, pending.command)
      setTimeout(pump)
    })
    this.handleEvent("send_empty", () => {
      const item = this.sending
      this.sending = null
      this.stalled = null
      done(item)
      if (item) unecho(item.stamp)
      try { localStorage.removeItem("sending:" + form.dataset.agent) } catch (_) {}
      setTimeout(pump)
    })

    // The acknowledgement frees the stored submission. The textarea
    // already belongs to the next draft, even if the two texts match.
    // Only the files the message took are let go: one given while it was
    // on its way, or not yet up when it went, stays for the next.
    this.handleEvent("sent", ({files, refs} = {}) => {
      done(this.sending)
      this.sending = null
      this.stalled = null
      try { localStorage.removeItem("sending:" + form.dataset.agent) } catch (_) {}
      form.querySelector("[data-stamp]").value = ""
      this.commands.updated()
      // Known by the upload's ref first: a pasted picture has no name, and
      // kept here it was given to the server again at its next restart
      // (`fresh`) and came back in the box.
      const gone = new Set(refs || [])
      this.held = this.held.filter(f => !gone.has(f._phxRef))
      // A server from before refs: by name.
      if (!refs) for (const name of files || []) {
        const i = this.held.findIndex(f => f.name === name)
        if (i >= 0) this.held.splice(i, 1)
      }
      keep()
      // The next one waiting, once this answer has been dealt with.
      setTimeout(pump)
    })

    box.addEventListener("paste", (e) => {
      // Some browsers (iOS Safari) give a pasted picture as an item, not a file.
      const data = e.clipboardData
      const files = [...(data?.files || [])]
      const items = [...(data?.items || [])].filter((i) => i.kind === "file").map((i) => i.getAsFile())
      const pasted = (files.length ? files : items).filter(Boolean)
      if (pasted.length) {
        e.preventDefault()
        this.give(pasted)
      }
    })

    // Files dropped on the conversation: taken here, not by LiveView's own
    // drop target, which handed them straight to the upload and kept no
    // copy, so a reload (a deploy) lost them.
    this.dropped = e => {
      const target = e.target.closest?.("[phx-drop-target]")
      const files = [...(e.dataTransfer?.files || [])]
      if (!target || !files.length) return
      e.preventDefault()
      e.stopPropagation()
      target.classList.remove("phx-drop-target-active")
      take(files)
    }
    addEventListener("drop", this.dropped, true)
    // Files dropped on this agent in the left column while it is open (before,
    // they went into its tray, and the box starts from that).
    // The keys go to the box, after what it already says. `window.focus`
    // is for the app: this page, of the several in its window, has them.
    const type = () => {
      window.focus()
      box.focus({preventScroll: true})
      box.setSelectionRange(box.value.length, box.value.length)
    }
    const take = files => { this.give(files); type() }
    form.addEventListener("loopyard:files", e => take(e.detail))
    // Come here by a drop on its row: done once the page is joined
    // (`fresh`). A box that took the keys while LiveView was still putting
    // the page together broke its patch, and the file input with it: the
    // files stayed in the tray and never came up. Not where it brings up a
    // keyboard over the page.
    this.arrived = () => {
      if (typesNext(form.dataset.agent) && matchMedia("(pointer: fine)").matches) type()
    }

    // A tap anywhere else puts the keys away, as a click elsewhere does
    // with a mouse (a touch screen leaves the box in focus). A tap here; a
    // drag only when it reads back (below).
    let from = null
    this.down = e => {
      from = [e.clientX, e.clientY]
      // Off to another page, perhaps: a message waiting for its last words goes first.
      if (!form.contains(e.target)) this.settling?.go()
    }
    this.up = e => {
      const tap = from && Math.hypot(e.clientX - from[0], e.clientY - from[1]) < 10
      from = null
      if (tap && document.activeElement === box && !form.contains(e.target)) box.blur()
    }
    addEventListener("pointerdown", this.down, {passive: true})
    addEventListener("pointerup", this.up, {passive: true})

    // Scrolling back to read what came before puts the keys away too, and
    // the box goes back to one line; a tap on it brings both back. A finger
    // moving down the screen is reading back; moving up is not.
    let touchY = null
    this.touchStart = e => { touchY = e.touches[0]?.clientY ?? null }
    const dropbox = form.querySelector("[data-dropbox]")
    this.touchMove = e => {
      const y = e.touches[0]?.clientY
      if (touchY == null || y == null || form.contains(e.target)) return
      if (y - touchY < 12) return
      touchY = null
      if (document.activeElement === box) box.blur()
    }
    addEventListener("touchstart", this.touchStart, {passive: true})
    addEventListener("touchmove", this.touchMove, {passive: true})

    // A press on the paperclip, the model or Send leaves the box in focus.
    // Taking the focus put the keys away, so on a phone the row moved down
    // before the press ended: the tap missed the paperclip, or its menu
    // opened where it used to be.
    const tools = form.querySelector("[data-box-tools]")
    tools?.addEventListener("mousedown", e => {
      if (document.activeElement === box) e.preventDefault()
    })

    // A thumb that slides a little as it presses Send still presses it, as
    // it does a button of the phone's own. WebKit gives no click past about
    // ten points of movement, though the finger lifts on the button: the
    // words stayed in the box and nothing said why (Brad, 2026-12-29). A
    // finger that slid off it, or that scrolled (`touchcancel`), does not.
    let pressed = null
    // Asked for each time: a page joined again can have a new one.
    const sender = e => e.target.closest?.('[data-box-tools] button[type="submit"]')
    // LiveView turns a form's buttons off until its submit is answered. Not
    // this one: a message sent meanwhile waits behind the one going.
    this.sendable = new MutationObserver(() => {
      const send = form.querySelector('[data-box-tools] button[type="submit"]')
      if (send?.disabled) send.disabled = false
    })
    this.sendable.observe(form, {subtree: true, childList: true, attributes: true, attributeFilter: ["disabled"]})
    form.addEventListener("touchstart", e => { pressed = sender(e) && e.touches.length === 1 ? {} : null }, {passive: true})
    form.addEventListener("touchcancel", () => { pressed = null }, {passive: true})
    form.addEventListener("click", e => { if (sender(e)) pressed = null })
    form.addEventListener("touchend", e => {
      const send = sender(e)
      if (!send) return
      const press = pressed, t = e.changedTouches[0], on = send.getBoundingClientRect()
      if (!press || t.clientX < on.left || t.clientX > on.right || t.clientY < on.top || t.clientY > on.bottom) {
        pressed = null
        return
      }
      // The click, where there is one, comes right behind.
      setTimeout(() => {
        if (pressed !== press || this.gone) return
        pressed = null
        form.requestSubmit(send)
      }, 80)
    }, {passive: true})

    // A key pressed while the last words are waited for is the next message's.
    box.addEventListener("beforeinput", () => this.settling?.go())
    this.hid = () => { if (document.hidden) this.settling?.go() }
    document.addEventListener("visibilitychange", this.hid)

    // The microphone beside Send, where an engine can hear (dictation.js).
    this.dictation = dictate({
      box,
      mic: form.querySelector("[data-mic]"),
      dropbox,
      said: form.querySelector("[data-dictation-said]"),
      agent: form.dataset.agent,
      // A phone stays awake while it listens (Hyperkit), so a minute with no
      // words heard ends it there and lets the phone sleep: a mic left on in
      // an empty room stops before the room's talk becomes a message. A
      // desk keeps the app's three.
      silence: window.matchMedia("(pointer: coarse)").matches ? 60 : undefined,
      changed: () => {
        // Words still arriving for a box whose agent was left: its page is
        // gone, and they are not this agent's draft (they were said to the
        // next one, which has them).
        if (this.gone) return
        size()
        // Words still coming join a message on its way out.
        if (this.settling) echo({stamp: this.settling.stamp, text: box.value})
        try { localStorage.setItem(key, box.value) } catch (_) {}
        draftsChanged()
      }
    })

    form.addEventListener("submit", (e) => {
      // The last words said are still being turned into text when Send is
      // pressed (the engine hears a moment behind the voice): what was said
      // before the press goes with this message, not the next. The message
      // is shown as sent at once, the box looks empty, and the last words
      // join it there; it goes when the engine has caught up, or in a
      // second whatever it hears. Waited for once: asked again as it went,
      // in a noisy room or with someone still talking, it never went (Brad,
      // 2026-12-26). Another press, a key, or leaving sends it right then.
      // (That press carries it: a form asked to submit while it submits
      // does nothing.)
      const again = this.going
      const settled = again ? null : this.settling || this.settled
      if (!again) {
        this.settling = this.settled = null
        form.removeAttribute("data-settling")
      }
      if (!again && !settled) {
        const caught = this.dictation?.settle?.(1000)
        if (caught) {
          e.preventDefault()
          e.stopImmediatePropagation()
          const submitter = e.submitter
          const settling = this.settling = {
            stamp: newStamp(),
            go: () => {
              if (this.settling !== settling) return
              this.settling = null
              form.removeAttribute("data-settling")
              if (this.gone) return
              this.settled = settling
              form.requestSubmit(submitter?.isConnected ? submitter : undefined)
            }
          }
          form.setAttribute("data-settling", "")
          echo({stamp: settling.stamp, text: box.value})
          caught.finally(settling.go)
          return
        }
      }
      // No connection, or one before it still going: it waits its turn in
      // the conversation, and the box is free for the next.
      const waits = !again && (!ready() || this.sending || this.out.length)
      const sheet = [...form.querySelectorAll('[id^="attached-"]:not([hidden])')]
      const attached = sheet.map(t => t.id.slice("attached-".length))
      const cleared = () => {
        this.commands.submitted()
        this.dictation?.sent()
        box.value = ""
        size()
        try { localStorage.removeItem(key) } catch (_) {}
        draftsChanged()
      }
      if (waits) {
        e.preventDefault()
        e.stopImmediatePropagation()
        const item = {
          stamp: settled?.stamp || newStamp(),
          text: box.value,
          command: this.commands.match(),
          files: boxFiles().filter(f => !this.sending?.files.includes(f)),
          attached
        }
        if (!item.text.trim() && !item.files.length && !item.attached.length) {
          if (settled) unecho(settled.stamp)
          return
        }
        // Its files leave the box with it, and go up when it goes.
        this.held = this.held.filter(f => !item.files.includes(f))
        for (const t of [...sheet, ...item.files.map(f => tile(f._phxRef))]) t?.setAttribute("hidden", "")
        if (ready()) {
          for (const f of item.files) if (f._phxRef != null) push("drop_file", {ref: f._phxRef})
          if (item.files.length) this.release()
        }
        if (settled) unecho(settled.stamp)
        queue(async () => {
          await stored
          await tray.put(agent, boxFiles())
        })
        const stored = this.wait(item)
        cleared()
        pump()
        return
      }
      this.sending = again || {
        stamp: settled?.stamp || newStamp(),
        text: box.value,
        command: this.commands.match(),
        files: [...this.held],
        attached,
        all: true
      }
      const {stamp, text, command} = this.sending
      form.querySelector("[data-stamp]").value = stamp
      echo({stamp, text, files: again ? again.files : undefined})
      try { if (!this.out.includes(again)) localStorage.setItem("sending:" + agent, JSON.stringify({stamp, text, command})) } catch (_) {}
      if (!again) cleared()
    }, true)
  },
  updated() { this.commands.updated(); this.attached() },
  destroyed() {
    this.gone = true
    this.commands.close()
    removeEventListener("drop", this.dropped, true)
    removeEventListener("pointerdown", this.down)
    removeEventListener("pointerup", this.up)
    removeEventListener("touchstart", this.touchStart)
    removeEventListener("touchmove", this.touchMove)
    document.removeEventListener("visibilitychange", this.hid)
    this.clearEchoes()
    this.sendable.disconnect()
    window.liveSocket.socket.off([this.closed])
    clearTimeout(this.offlineSoon)
    document.getElementById("outgoing")?.removeEventListener("click", this.stalledClick)
    clearInterval(this.watch)
    this.boxSized?.disconnect()
    this.dictation?.destroy()
  },
  disconnected() {
    this.commands.close()
    this.linkLost()
    this.offline(true)
  },
  // Back after the link went: the server's new page process says so
  // (`fresh`, above), and the files and the messages waiting go then.
  reconnected() {}
}

// COPY. The text is asked of the server when the button is pressed (it is
// not in the page), and goes to the clipboard. Where the browser has no
// clipboard to give (a page not on https or localhost), the text is opened
// instead, to be copied by hand.
// Remote access is sold through the App Store, where there is one (the
// app). This is a bridge only: it tells the page what the store sells, in the
// store's own words, and hands on every subscription the customer has among
// these ids, as Apple signed them, whenever that may have changed. The server
// decides everything.
Hooks.Subscribe = {
  mounted() {
    const ids = (this.el.dataset.products || "").split(" ").filter(Boolean)
    if (!purchases.available()) return this.pushEvent("store", {})

    const hand = (list, more = {}) =>
      this.pushEvent("receipts", {receipts: list.map(({id, receipt, expires}) => ({id, receipt, expires})), ...more})
    this.ask = () => {
      purchases.products(ids).then(products => this.pushEvent("store", {products}))
      purchases.current(ids).then(list => hand(list))
    }
    this.ask()
    this.stop = purchases.onPurchase(() => purchases.current(ids).then(list => hand(list)))

    this.handleEvent("buy", ({id}) =>
      purchases.buy(id).then(bought => {
        if (bought.status !== "bought") return this.pushEvent("bought", {status: bought.status})
        // The new one, with the rest, even if the store has not listed it yet.
        purchases.current(ids).then(list => hand(list.some(p => p.id === bought.id) ? list : list.concat([bought])))
      }))
    this.handleEvent("restore", () => purchases.restore(ids).then(list => hand(list, {restored: true})))
    this.handleEvent("manage", () => purchases.manage().then(() => purchases.current(ids)).then(list => hand(list)))
  },
  // A new page process knows nothing yet: asked again.
  reconnected() { this.ask && this.ask() },
  destroyed() { this.stop && this.stop() },
}

// ALERTS. Where alerts to this device go is said again each time the app
// comes to the front (a token changes; a server may have lost it), and what
// is over is taken off the lock screen. Each address the app reaches this
// server at has a key of its own: one not asked yet is asked for quietly,
// since the person already said yes here.
const notices = {
  shell: () => window.shellNotifications,
  async say(body) {
    const reply = await fetch("/alerts/device", {
      method: "POST",
      headers: {"content-type": "application/json", "x-csrf-token": document.querySelector("meta[name=csrf-token]").content},
      body: JSON.stringify(body)
    })
    if (!reply.ok) throw new Error(reply.status)
    return reply.json()
  },
  async sync() {
    if (!this.shell() || document.visibilityState !== "visible") return
    // Several panes are several pages of one app: one of them is enough.
    const last = Number(localStorage.getItem("loopyard:notices") || 0)
    if (Date.now() - last < 30_000) return
    localStorage.setItem("loopyard:notices", Date.now())
    let now = await this.shell().status()
    let said = await this.say(now.address ? {address: now.address} : {})
    if (now.status === "off" && said.wanted) {
      now = await this.shell().enable()
      if (now.address) said = await this.say({address: now.address})
    }
    if (now.status !== "failed") await this.shell().keep(said.keep, {server: said.server})
  }
}
if (notices.shell()) {
  const sync = () => notices.sync().catch(() => {})
  document.addEventListener("visibilitychange", sync)
  sync()
}
Hooks.Notices = {
  mounted() {
    if (!notices.shell()) return this.pushEvent("standing", {status: "none"})
    this.look = () => notices.shell().status().then(({status, reason}) => this.pushEvent("standing", {status, reason}))
    this.look()
    // Back from the system's settings, where it may have been changed.
    this.seen = () => { if (document.visibilityState === "visible") this.look() }
    document.addEventListener("visibilitychange", this.seen)
    this.handleEvent("alerts-on", async () => {
      const now = await notices.shell().enable()
      if (now.address) await notices.say({address: now.address}).catch(() => { now.status = "failed" })
      this.pushEvent("standing", {status: now.status, reason: now.reason})
    })
    this.handleEvent("alerts-off", async () => {
      await notices.say({off: true}).catch(() => {})
      const now = await notices.shell().disable()
      this.pushEvent("standing", {status: now.status})
    })
    this.handleEvent("alerts-settings", () => notices.shell().settings())
  },
  reconnected() { this.look && this.look() },
  destroyed() { this.seen && document.removeEventListener("visibilitychange", this.seen) }
}

// VIEWS. The right column's view buttons (`[data-inspect]`, Keynote's way):
// shut, a press opens it (the server is told which view by the button's own
// phx-click); open, a press on the view it shows shuts it. Which is open is
// the one class the CSS reads (`side-flip`), so this only flips it.
document.addEventListener("click", (e) => {
  const btn = e.target.closest("[data-inspect]")
  const side = btn && document.querySelector("[data-side]")
  if (!side) return
  const open = getComputedStyle(side).visibility !== "hidden" && side.getBoundingClientRect().width > 0
  if (!open || btn.getAttribute("aria-pressed") === "true") document.documentElement.classList.toggle("side-flip")
})

// COPY. Any `[data-copy-text]` button, on any page, LiveView or not (the
// sign-in page is not): its text to the clipboard, a tick for a moment.
document.addEventListener("click", (e) => {
  const btn = e.target.closest("[data-copy-text]")
  if (!btn || !navigator.clipboard) return
  navigator.clipboard.writeText(btn.dataset.copyText).then(() => {
    btn.dataset.copied = ""
    const said = btn.querySelector("[data-copy-said]")
    if (said) said.textContent = "Copied"
    setTimeout(() => { delete btn.dataset.copied; if (said) said.textContent = "" }, 1500)
  }, () => {})
})

Hooks.Copy = {
  mounted() {
    this.el.addEventListener("click", async () => {
      const url = this.el.dataset.url, was = this.el.textContent
      // Text already on the page is copied as it is (`data-text`).
      const given = this.el.dataset.text
      try {
        const text = given != null ? Promise.resolve(given) : fetch(url).then((r) => r.text())
        if (window.ClipboardItem && navigator.clipboard?.write) {
          await navigator.clipboard.write([new ClipboardItem({"text/plain": text.then((t) => new Blob([t], {type: "text/plain"}))})])
        } else {
          await navigator.clipboard.writeText(await text)
        }
        this.el.textContent = "Copied"
        setTimeout(() => { this.el.textContent = was }, 1500)
      } catch (_e) {
        if (url) window.open(url, "_blank", "noopener")
      }
    })
  }
}

// A MACHINE'S TERMINAL (LoopyardWeb.TerminalLive). xterm.js is its own
// file (`data-src`, terminal.js), fetched by the one page that has a
// terminal, so it adds nothing to every other page. Given this file's
// Phoenix Socket rather than carrying a second copy.
Hooks.Terminal = {
  mounted() {
    const go = () => { if (this.el.isConnected) this.view = window.LoopyardTerminal.mount(this.el, Socket) }
    if (window.LoopyardTerminal) return go()
    const script = document.createElement("script")
    script.src = this.el.dataset.src
    script.onload = go
    document.head.appendChild(script)
  },
  destroyed() { this.view?.destroy() }
}

// A MACHINE'S SCREEN (LoopyardWeb.ScreenLive). noVNC is its own module
// (`data-src`, screen.js), fetched by the one page that shows a screen, so
// it adds nothing to every other page. Nothing it carries passes through
// this hook or LiveView: it opens its own socket.
Hooks.Screen = {
  mounted() {
    const go = () => { if (this.el.isConnected) this.view = window.LoopyardScreen.mount(this.el) }
    if (window.LoopyardScreen) return go()
    // A module's load event comes before its top-level await is done:
    // screen.js says when it is ready.
    window.addEventListener("loopyard:screen", go, {once: true})
    if (document.querySelector("script[data-screen-js]")) return
    const script = document.createElement("script")
    script.type = "module"
    script.dataset.screenJs = ""
    script.src = this.el.dataset.src
    document.head.appendChild(script)
  },
  destroyed() { this.view?.destroy() }
}

// SHARE A LINK. The system's share sheet with the page's address (Messages,
// Mail, AirDrop, Copy); where there is none, the address is copied.
Hooks.ShareLink = {
  mounted() {
    this.el.addEventListener("click", async () => {
      // A link that is not a web address (the app's own) goes as text
      // (`data-text`): a share sheet takes only web addresses as links.
      const text = this.el.dataset.text
      const url = this.el.dataset.url || text
      if (navigator.share) {
        try { await navigator.share(text != null ? {text} : {url}) } catch (_e) {}
        return
      }
      try {
        await navigator.clipboard.writeText(url)
        this.el.title = "Link copied"
        setTimeout(() => { this.el.title = "Share link" }, 1500)
      } catch (_e) { window.prompt("Link", url) }
    })
  }
}

// One creation form. Keep its radios, keyboard and folder field in sync.
// The server decides what can be picked on the selected machine and account.
Hooks.Picker = {
  mounted() {
    const box = () => this.el.querySelector('input[name="agent[folder]"]')
    const picker = () => this.el.querySelector("#folder-picker")
    // A picker closes once its choice is made (a machine, a model), and
    // its line in the summary takes the focus back. Choosing an account
    // keeps it open: its models are chosen next.
    const closePicker = pop => {
      if (!pop?.matches(":popover-open")) return
      pop.hidePopover()
      this.el.querySelector(`[popovertarget="${pop.id}"]`)?.focus({preventScroll: true})
    }
    const closeChoice = target => {
      if (target.type === "radio" && target.hasAttribute("data-close")) closePicker(target.closest("[popover]"))
    }
    // A tap on the current choice is still a choice, even though it
    // doesn't fire change. Arrow keys can move freely before Enter.
    let arrow = false
    this.el.addEventListener("keyup", () => { arrow = false })
    this.el.addEventListener("pointerdown", () => { arrow = false })
    this.el.addEventListener("click", e => { if (!arrow) closeChoice(e.target) })
    // Opened for a machine (Start an agent on it): the box takes the typing,
    // after what is in it.
    // Folders are read only while their picker is open.
    this.el.querySelector("#new-folder-pop")?.addEventListener("toggle", e => {
      if (e.newState === "closed") this.pushEvent("done", {})
    })
    const taken = box()
    if (taken?.hasAttribute("data-take")) {
      taken.closest("[popover]")?.showPopover()
      taken.focus()
      taken.setSelectionRange(taken.value.length, taken.value.length)
    }
    this.el.addEventListener("keydown", (e) => {
      if (e.isComposing) return
      arrow = e.key.startsWith("Arrow") && e.target.type === "radio"
      if (e.key === "Enter" && e.target.type === "radio") {
        e.preventDefault()
        closeChoice(e.target)
        return
      }
      // Escape closes the picker, as the web's popover does by itself.
      if (e.key === "Escape") return
      if (!picker().contains(e.target)) return
      const results = this.el.querySelector("#found-pop")
      const current = results && results.dataset.query === box().value
      if (e.target === box() && e.key === "ArrowDown" && !results) {
        e.preventDefault()
        this.pushEvent("browse", {})
        return
      }
      // Tab finishes what is being typed with the first folder that matches,
      // as a shell does. With nothing part-typed it moves on as Tab should.
      if (e.key === "Tab" && !e.shiftKey && !e.altKey && document.activeElement === box()) {
        const typed = box().value.trim()
        const part = typed !== "" && !typed.endsWith("/")
        const first = [...this.el.querySelectorAll("#found [phx-value-path]")].find((el) => el.textContent.trim() !== "..")
        if (current && part && first) { e.preventDefault(); first.click() }
        return
      }
      // Return accepts a folder. Only the Create button submits the form,
      // even while the server is still looking up the first few letters.
      if (e.target === box() && e.key === "Enter") {
        e.preventDefault()
        if (!results) { closePicker(box().closest("[popover]")); return }
        if (!current || results.querySelector('[role="status"]')) return
        const match = results.querySelector("#found [phx-value-use]")
        if (match) match.click()
        else if (box().value.trim().match(/^(~(\/|$)|\/)/)) closePicker(box().closest("[popover]"))
        return
      }
      if (e.key !== "ArrowDown" && e.key !== "ArrowUp") return
      if (!current) return
      const stops = [box(), ...results.querySelectorAll("button")]
      const next = stops[stops.indexOf(document.activeElement) + (e.key === "ArrowDown" ? 1 : -1)]
      if (next) { e.preventDefault(); next.focus() }
    })
    // A folder picked from the list: the server says the path and it is
    // written into the box here, whether or not the box is in focus. With a
    // keyboard the box is taken up again; on a touch screen the keys go away
    // so the list can be seen.
    this.handleEvent("folder", ({path, machine, use}) => {
      if (machine !== picker().dataset.machine) return
      const b = box()
      b.value = path
      if (use) { closePicker(b.closest("[popover]")); return }
      const found = picker().querySelector("#found")
      if (found) found.scrollTop = 0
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
// In the app (and from the home screen) the page is pinned to a window that
// already ends where the keys begin, so it is never right for it to be
// moved, typing or not: WebKit still moves it to "show" the box, which left
// the box at the top of the screen over a blank page. (Leaving this to a
// native hold in the app, Hyperkit 0.33, brought that back: Brad,
// 2026-12-10.)
// Hyperkit's settle() does it, and brings back a page an iPad's docked
// keyboard panned out of sight; `.app` is both the app and the home screen.
settle({page: ".h-page", pinned: () => document.documentElement.classList.contains("app")})

let audio = null, rest = null
// The sound output is open only while a tone plays. Left running, even
// silent, it holds the machine's speakers open, which can be heard on some.
const quiet = () => { clearTimeout(rest); rest = setTimeout(() => { if (audio) audio.suspend() }, 1500) }
const soundOn = () => { try { return localStorage.getItem("loopyard:sound") == "on" } catch (_e) { return false } }
// Only for someone who is here. Displays asleep or the screen locked, the
// page is hidden; a page nobody has touched in a while is a machine left
// running. So: a page that is seen and was used in the last half hour, or one
// out of sight (another app in front) used in the last ten minutes, as a
// person waiting on an agent would.
let lastUsed = Date.now()
for (const event of ["pointerdown", "keydown", "wheel", "touchstart", "focus"]) {
  addEventListener(event, () => { lastUsed = Date.now() }, {passive: true, capture: true})
}
const someoneHere = () => {
  const idle = Date.now() - lastUsed
  return document.visibilityState === "visible" ? idle < 30 * 60_000 : idle < 10 * 60_000
}
// In the app on a phone or a tablet, a page's sound shares the app's audio
// session with the microphone: opening, playing or suspending it while
// dictation listens can take the session from the microphone (Hyperkit's
// dictation plays nothing from the page there for the same reason). So no
// chime while the app is dictating; the app's own tones say it is listening.
const sharesTheMicrophone = () => sharesMicrophone() && dictating()
const play = kind => {
  if (!audio || !soundOn() || !TONES[kind] || !someoneHere() || sharesTheMicrophone()) return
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
// What Claude is waiting on is held over the message box only while its own
// card is out of sight: with the card on screen the pin would say it twice.
// The agents as the app's sidebar, beside the main screen: the app says
// where that screen is whenever it moves, and the server lights its row.
Hooks.MainPane = {
  mounted() {
    this.stop = onMessage("main", (detail, from) => {
      if (from !== "shell" || !detail?.url) return
      try { this.pushEvent("main_at", {path: new URL(detail.url).pathname}) } catch (_) {}
    })
  },
  destroyed() { this.stop() },
}

Hooks.Asks = {
  mounted() {
    this.seen = new Set()
    this.watcher = new IntersectionObserver(entries => {
      entries.forEach(entry => entry.isIntersecting ? this.seen.add(entry.target.id) : this.seen.delete(entry.target.id))
      this.show()
    }, {threshold: 0})
    // Typing in the card is being at it, though the keys hide most of it.
    this.typing = () => this.show()
    document.addEventListener("focusin", this.typing)
    document.addEventListener("focusout", this.typing)
    this.updated()
  },
  updated() {
    this.watcher.disconnect()
    const here = new Set()
    this.el.querySelectorAll("[data-ask]").forEach(pin => {
      const card = document.getElementById(pin.dataset.ask)
      if (card) { here.add(card.id); this.watcher.observe(card) }
    })
    this.seen.forEach(id => here.has(id) || this.seen.delete(id))
    this.show()
  },
  show() {
    // Any of its card in view (a two-question card with the keys up never
    // showed a quarter of itself, and the pin sat over it): the pin steps aside.
    this.el.querySelectorAll("[data-ask]").forEach(pin => {
      const card = document.getElementById(pin.dataset.ask)
      pin.hidden = this.seen.has(pin.dataset.ask) || !!(card && card.contains(document.activeElement))
    })
  },
  destroyed() {
    this.watcher.disconnect()
    document.removeEventListener("focusin", this.typing)
    document.removeEventListener("focusout", this.typing)
  },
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
      word()
      if (sharesTheMicrophone()) return
      audio = audio || new (window.AudioContext || window.webkitAudioContext)()
      play("done")
    })
    // A page opened with sound already on plays from the first press or key
    // anywhere (not one made while the app is dictating: a later one).
    const open = () => {
      if (audio) { removeEventListener("pointerdown", open); return }
      if (sharesTheMicrophone()) return
      audio = new (window.AudioContext || window.webkitAudioContext)()
      quiet()
      removeEventListener("pointerdown", open)
    }
    if (soundOn() && !audio) addEventListener("pointerdown", open)
    this.handleEvent("chime", ({kind}) => play(kind))
  }
}

// The server says a page is finished (a sheet closes) or opens an address
// outside (a sign-in): `Hyperkit.Shell.close/2` and `open_outside/2`.
fromServer()

// What the page itself marks while dictation listens (the box listening, how
// loud the voice is) the server knows nothing of: a patch keeps them
// (Hyperkit's keepListening).

// The socket for the scheme the page came over: each reads the session
// cookie kept for that scheme (LoopyardWeb.Session).
//
// A WebSocket refused outright is given up on for long polling: Safari on a
// phone refuses one to a certificate nobody signed. One that is only slow is
// not: over a slow link (a plane) long polling is slower still, and the page
// stayed on it. So where a WebSocket has opened before, it is a WebSocket,
// unless the network turns out to block them (below).
const socketWorks = "websocket-opened"
let opened = false
try {
  opened = !!localStorage.getItem(socketWorks)
  if (opened) sessionStorage.removeItem("phx:fallback:LongPoll")
} catch (_) {}
const liveSocket = new LiveSocket(location.protocol === "https:" ? "/live/secure" : "/live", Socket, {
  // The app draws the page's columns as panes of their own (Hyperkit's
  // split, whose pages talk over `shellBus`): the server leaves its copies
  // empty (LoopyardWeb.Me).
  params: {_csrf_token: csrfToken, panes: !!window.shellBus, localPreview: typeof window.shellPreview === "function", resumes: true},
  hooks: Hooks,
  uploaders: Uploaders,
  dom: {onBeforeElUpdated: (from, to) => { keepListening(from, to); return true }},
  longPollFallbackMs: opened ? undefined : 15000
})
liveSocket.socket.onOpen(() => {
  if (liveSocket.socket.transport !== WebSocket) return
  opened = true
  liveSocket.socket.longPollFallbackMs = undefined
  try { localStorage.setItem(socketWorks, "1") } catch (_) {}
})
// Blocked, not away: the server answers a plain request, time after time,
// and still no WebSocket opens.
let answered = 0
setInterval(async () => {
  if (liveSocket.isConnected() || document.hidden) { answered = 0; return }
  const ok = await fetch("/manifest.webmanifest", {method: "HEAD", cache: "no-store"}).then(r => r.ok, () => false)
  answered = ok && !liveSocket.isConnected() ? answered + 1 : 0
  if (answered >= 4) liveSocket.socket.longPollFallbackMs = 15000
}, 10000)

// A tab left in the background says what its agent is doing ("shop · Needs
// you"). LiveView puts a changed title on the next animation frame, and a tab
// nobody is looking at has none, so its title would wait until it is looked
// at. Set it as the change arrives instead.
liveSocket.socket.onMessage(({event, payload}) => {
  const change = event === "diff" ? payload : payload?.response?.diff || payload?.response?.rendered
  if (change && typeof change.t === "string" && change.t.trim() !== "") document.title = change.t
})

window.liveSocket = liveSocket
beforeJoined(outgoingCard, draftsChanged)
liveSocket.connect()

// The app's window has Share and Open in browser in its toolbar: each clicks
// the page's own (a picture is shared as the file).
addEventListener("click", e => {
  const b = e.target.closest?.("[data-look-do]")
  if (b) document.querySelector(b.dataset.lookDo === "share" ? "#look [data-slide-share]" : "#look [data-slide-browser]")?.click()
})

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

// A column's edge (`data-resize`, UI.Frame), dragged to make the agents or the
// details wider in a browser. The width is a CSS variable on <html>, kept in a
// cookie for this browser, from which the server writes it on every page
// (Layouts.columns_style/1): a page opens at its widths with nothing moving.
// The bounds are the server's too.
const columns = {
  rail: {cookie: "ly-rail-w", prop: "--rail-w", min: 200, max: 440, grows: 1},
  side: {cookie: "ly-side-w", prop: "--side-w", min: 260, max: 560, grows: -1}
}

const setColumn = (col, px) => {
  const width = Math.round(Math.min(col.max, Math.max(col.min, px)))
  document.documentElement.style.setProperty(col.prop, width + "px")
  return width
}

const keepColumn = (col, width) => {
  const age = width == null ? 0 : 60 * 60 * 24 * 365
  document.cookie = `${col.cookie}=${width ?? ""}; path=/; max-age=${age}; samesite=lax`
}

document.addEventListener("pointerdown", (e) => {
  const edge = e.target.closest?.("[data-resize]")
  if (!edge || e.button !== 0) return
  const col = columns[edge.dataset.resize]
  const start = e.clientX
  const from = edge.parentElement.getBoundingClientRect().width
  let width = from
  e.preventDefault()
  edge.setPointerCapture(e.pointerId)
  document.documentElement.classList.add("resizing")
  const move = (m) => { width = setColumn(col, from + col.grows * (m.clientX - start)) }
  const end = () => {
    edge.removeEventListener("pointermove", move)
    document.documentElement.classList.remove("resizing")
    if (width !== from) keepColumn(col, width)
  }
  edge.addEventListener("pointermove", move)
  edge.addEventListener("pointerup", end, {once: true})
  edge.addEventListener("pointercancel", end, {once: true})
})

// A double click puts the column back as it was drawn.
document.addEventListener("dblclick", (e) => {
  const edge = e.target.closest?.("[data-resize]")
  if (!edge) return
  const col = columns[edge.dataset.resize]
  document.documentElement.style.removeProperty(col.prop)
  keepColumn(col, null)
})

// From the keyboard: the arrows move the edge as a pointer would.
document.addEventListener("keydown", (e) => {
  const edge = e.target.closest?.("[data-resize]")
  if (!edge || !["ArrowLeft", "ArrowRight"].includes(e.key)) return
  e.preventDefault()
  const col = columns[edge.dataset.resize]
  const step = (e.key === "ArrowRight" ? 16 : -16) * col.grows
  keepColumn(col, setColumn(col, edge.parentElement.getBoundingClientRect().width + step))
})
