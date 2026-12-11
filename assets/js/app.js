// The browser does as little as possible: LiveView renders everything on the
// server. The four hooks, and the tab title at the end, are the parts only a
// browser can do.
import "phoenix_html"
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import {dictate, dictating, draftsChanged} from "./dictation"

const Hooks = {}

// Keeps the conversation at the bottom while new output arrives, unless the
// reader has scrolled up to look at something; then it keeps what is being
// read where it is, whatever is put in or taken out above it.
Hooks.Scroll = {
  mounted() {
    const el = this.el
    // Its own keeping (below) does what a browser's scroll anchoring would,
    // which Safari does not have; app.css turns the browser's off.
    // The box's shape as last dealt with: what a scroll is told apart by.
    const seen = () => { this.shape = el.clientHeight + "/" + el.scrollHeight }
    const bottom = () => { el.scrollTop = el.scrollHeight; seen() }
    // Following the end as words come in: Claude hands them over a paragraph
    // at a time, and a jump of a paragraph a frame reads as a jolt. The
    // scroll eases to the new end over a quarter second instead, aiming at
    // wherever the end is by then. A hand on the page stops it at once.
    const still = matchMedia("(prefers-reduced-motion: reduce)")
    const stop = () => { cancelAnimationFrame(this.glideFrame); this.gliding = false }
    const glide = () => {
      const from = el.scrollTop
      const far = el.scrollHeight - el.clientHeight - from
      if (far <= 0) return seen()
      if (far < 4 || still.matches || document.hidden) { stop(); return bottom() }
      cancelAnimationFrame(this.glideFrame)
      this.gliding = true
      const start = performance.now()
      const step = (now) => {
        const t = Math.min(1, (now - start) / 240)
        el.scrollTop = from + (el.scrollHeight - el.clientHeight - from) * (1 - (1 - t) ** 3)
        seen()
        if (t < 1) this.glideFrame = requestAnimationFrame(step)
        else { this.gliding = false; bottom() }
      }
      this.glideFrame = requestAnimationFrame(step)
    }
    for (const kind of ["wheel", "touchstart", "keydown"])
      el.addEventListener(kind, stop, {passive: true})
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
    const note = () => {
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
      if (moved) el.scrollTop += moved
    }
    // A piece is asked for once at a time; its answer is the page changed.
    const ask = (event) => {
      if (this.asking) return
      this.asking = true
      clearTimeout(this.giveUp)
      this.giveUp = setTimeout(() => { this.asking = false }, 5000)
      this.pushEvent(event, {}, () => { clearTimeout(this.giveUp); this.asking = false })
    }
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
    el.addEventListener("click", (e) => {
      if (!e.target.closest("[data-bottom]")) return
      this.pinned = true
      this.mark()
      if (short()) this.pushEvent("latest", {}, () => { this.pinned = true; this.mark(); bottom() })
      else el.scrollTo({top: el.scrollHeight, behavior: "smooth"})
    })
    // A hand leaves the end, not the page changing shape under it (a window
    // resized, a bar's height, a view put in another's place): a scroll that
    // comes with the box a size nothing here has dealt with yet is followed
    // to the end.
    // Once a frame, however many scroll events came: a phone sends several a
    // frame, and each measured the page (the probe's reports showed the
    // conversation's own scrolling some 40 ms late a second). A piece is
    // asked for well before the reader reaches it, so it arrives while they
    // read, not under their finger.
    let scrolled = false
    const onScroll = () => {
      scrolled = false
      if (this.gliding) return
      const was = this.shape
      seen()
      if (was !== this.shape && this.pinned) return bottom()
      const left = below()
      this.below = left
      this.pinned = left < 120 && !short()
      this.mark()
      // Measured after a change and before it is kept, the item would be
      // where the change left it: it is noted again once that is done.
      if (!queued) note()
      if (el.scrollTop < 1500 && !this.pinned && el.querySelector("[data-earlier]")) ask("earlier")
      else if (left < 1500 && short()) ask("later")
    }
    el.addEventListener("scroll", () => {
      if (!scrolled) { scrolled = true; requestAnimationFrame(onScroll) }
    }, {passive: true})
    // Once a frame at most: output arrives a few words at a time, and
    // measuring the page for each change kept a phone busy (and hot) while
    // an agent wrote.
    // A page whose top is near (or in) view while there is more above is
    // filled from above by itself: sixty items can fold into a few lines
    // ("Ran 21 commands…"), too short to scroll, and the piece before was
    // only asked for on a scroll, so the page stood on "Show earlier".
    const fill = () => {
      if (el.scrollTop < 1500 && el.querySelector("[data-earlier]")) ask("earlier")
    }
    const follow = () => {
      queued = false
      if (this.pinned) glide()
      else {
        const was = this.below ?? below()
        keep()
        if (!this.asking && !this.fresh && below() > was + 8) { this.fresh = true; this.mark() }
      }
      this.below = below()
      seen()
      note()
    }
    this.observer = new MutationObserver(() => {
      if (!queued) { queued = true; requestAnimationFrame(() => { follow(); fill() }) }
    })
    this.observer.observe(el, {childList: true, subtree: true, characterData: true})
    // An image that finishes loading makes the page taller.
    el.addEventListener("load", () => {
      if (this.pinned) bottom()
      else { keep(); note() }
    }, true)
    // A keyboard coming up, or a window resized, makes the page shorter.
    // So does the message box growing or shrinking under the conversation
    // (a line more as one types or dictates): the page keeps to the end at
    // once, never gliding, so the conversation does not bob with the box.
    this.sized = new ResizeObserver(() => { if (this.pinned) { stop(); bottom() }; seen() })
    this.sized.observe(el)
    const foot = el.querySelector("#composer")
    if (foot) this.sized.observe(foot)
    this.handleEvent("sent", () => { if (this.pinned) bottom() })
    // Opened at one message's own address: show that one, not the newest.
    this.handleEvent("at", ({id}) => {
      const item = document.getElementById(id)
      // Away only if showing it took the reader from the end: a rewind
      // asked about in view moves nothing, and kept Send an arrow.
      if (!item) return
      item.scrollIntoView({block: "nearest"})
      this.pinned = below() < 120 && !short()
      this.mark()
      note()
    })
    bottom()
    fill()
  },
  // An update from the server rewrites the element's attributes.
  updated() { this.mark() },
  destroyed() { this.observer.disconnect(); this.sized.disconnect(); clearTimeout(this.giveUp) }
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
  // The app's sidebar is a page of its own beside the main one: the files
  // go to it over the app's bus, and the row takes it to the agent.
  else if (document.documentElement.classList.contains("shell-pane-sidebar") && window.shellBus) {
    window.shellBus.post("main", "files", {agent, files})
    row.click()
  }
  else { carried = {agent, files}; row.click() }
})
// Files that came from the sidebar beside this page (above): taken as if
// dropped here, by the agent's box now or once the page has gone to it.
addEventListener("shell:message", e => {
  const {name, detail} = e.detail || {}
  if (name !== "files" || !detail?.agent || !detail.files?.length) return
  const here = document.querySelector(`#composer[data-agent="${CSS.escape(detail.agent)}"]`)
  if (here) here.dispatchEvent(new CustomEvent("loopyard:files", {detail: detail.files}))
  else carried = {agent: detail.agent, files: detail.files}
})

// A sheet that is done closes itself (the server says when): its link back
// says `data-shell="dismiss"`, which the app takes as closing the sheet, and
// a browser as going back to the page.
// A turn opened on its own while the agent is still working on it opens at
// its newest step and keeps to it as steps and output arrive, like a log
// being tailed. Scrolled up, it stays where it was put; scrolled back to
// the end, it keeps to it again. A finished turn opens at its start.
// How long Claude has been at its turn, from when it began (data-since, ms),
// counted up each second: "12s", "4:05", "1:02:09".
Hooks.Elapsed = {
  mounted() { this.tick(); this.timer = setInterval(() => this.tick(), 1000) },
  updated() { this.tick() },
  destroyed() { clearInterval(this.timer) },
  tick() {
    const s = Math.max(0, Math.floor((Date.now() - Number(this.el.dataset.since)) / 1000))
    const pad = (n) => String(n).padStart(2, "0")
    const h = Math.floor(s / 3600), m = Math.floor(s / 60) % 60
    this.el.textContent = s < 60 ? `${s}s` : h > 0 ? `${h}:${pad(m)}:${pad(s % 60)}` : `${m}:${pad(s % 60)}`
  }
}

Hooks.Tail = {
  mounted() {
    const el = this.el
    const live = () => el.hasAttribute("data-live")
    this.pinned = live()
    const end = () => { el.scrollTop = el.scrollHeight }
    if (this.pinned) end()
    el.addEventListener("scroll", () => {
      this.pinned = el.scrollHeight - el.scrollTop - el.clientHeight < 48
    }, {passive: true})
    this.grew = new ResizeObserver(() => { if (this.pinned && live()) end() })
    for (const child of el.children) this.grew.observe(child)
  },
  updated() {
    for (const child of this.el.children) this.grew.observe(child)
    if (this.pinned && this.el.hasAttribute("data-live")) this.el.scrollTop = this.el.scrollHeight
  },
  destroyed() { this.grew?.disconnect() }
}

Hooks.Dismiss = {
  mounted() { this.handleEvent("dismiss", () => this.el.querySelector("[data-dismiss]")?.click()) }
}

// Files given to a message and not yet sent, kept in the browser (IndexedDB,
// which holds File objects as they are) by agent: a page reloaded (a new
// version of the app, a crash, a closed tab) gives them back to the box.
const tray = {
  db: null,
  open() {
    return this.db ||= new Promise((ok, no) => {
      const r = indexedDB.open("loopyard-tray", 1)
      r.onupgradeneeded = () => r.result.createObjectStore("files")
      r.onsuccess = () => ok(r.result)
      r.onerror = () => no(r.error)
    })
  },
  async put(agent, files) {
    try {
      const store = (await this.open()).transaction("files", "readwrite").objectStore("files")
      files.length ? store.put(files, agent) : store.delete(agent)
    } catch (_) {}
  },
  async get(agent) {
    try {
      const db = await this.open()
      return await new Promise(ok => {
        const r = db.transaction("files").objectStore("files").get(agent)
        r.onsuccess = () => ok(r.result || [])
        r.onerror = () => ok([])
      })
    } catch (_) { return [] }
  }
}

// The message box: grows with its text, sends on Enter where there is a real
// keyboard, keeps an unsent draft, and never clears text it could not send.
Hooks.Composer = {
  mounted() {
    const form = this.el
    const box = form.querySelector("textarea")
    const key = "draft:" + form.dataset.agent
    // An empty box is one line, by its own CSS, and is not measured: iOS
    // counts the placeholder in what it measures, and a box measured while
    // the page was moving (the keys going) was left several lines tall.
    // Measuring means letting the box fall to its natural height for an
    // instant, and the conversation it sits under loses its place with it
    // (the browser pulls the scroll in as the page gets shorter): put back
    // where it was, or every word dictated jerked the page up and back.
    const scroller = form.closest("[phx-hook=Scroll]")
    const size = () => {
      const at = scroller?.scrollTop
      if (box.value === "") box.style.height = ""
      else {
        box.style.height = "auto"
        box.style.height = Math.min(box.scrollHeight, 256) + "px"
      }
      if (scroller && at != null) scroller.scrollTop = at
    }
    // A box that changes width wraps its text again.
    let width = box.clientWidth
    this.boxSized = new ResizeObserver(() => {
      if (box.clientWidth !== width) { width = box.clientWidth; size() }
    })
    this.boxSized.observe(box)
    try { box.value = localStorage.getItem(key) || "" } catch (_) {}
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
    this.held = []
    const keep = () => tray.put(form.dataset.agent, this.held)
    this.give = files => {
      files = [...files]
      if (!files.length) return
      this.held.push(...files)
      keep()
      try { this.upload("files", files) } catch (e) { console.error(e) }
    }
    form.addEventListener("change", e => {
      const input = e.target
      if (input.type === "file" && input.files?.length && !input.hasAttribute("data-camera")) {
        for (const f of input.files) if (!this.held.includes(f)) this.held.push(f)
        keep()
      }
    }, true)
    form.addEventListener("click", e => {
      const name = e.target.closest("[data-drop-name]")?.dataset.dropName
      if (name) { this.held = this.held.filter(f => f.name !== name); keep() }
    })
    // The server's page process is new (this page's first, or one after a
    // restart) and holds no files: give it every file held here, or kept
    // from a page before this one, and send what was owed.
    // A server running other code than this page (it was updated): the page
    // loads again, whole, rather than run old scripts against new pages.
    // Nothing is lost: the words are the draft, the files are in the tray,
    // and a message on its way is kept with its stamp (below).
    this.handleEvent("fresh", async ({build}) => {
      const mine = document.querySelector("script[phx-track-static]")?.getAttribute("src")
      if (build && mine && build !== mine) { location.reload(); return }
      if (!this.held.length) this.held = await tray.get(form.dataset.agent)
      for (const f of this.carried || []) if (!this.held.some(h => h.name === f.name && h.size === f.size)) this.held.push(f)
      this.carried = null
      // Copies: LiveView skips a file it already took on this input, though
      // the process that took it is gone.
      this.held = this.held.map(f => new File([f], f.name, {type: f.type, lastModified: f.lastModified}))
      if (this.held.length) {
        tray.put(form.dataset.agent, this.held)
        try { this.upload("files", this.held) } catch (e) { console.error(e) }
      }
      // A message that was on its way when the page or the link went: sent
      // again with its stamp. If it went, the server says so and that is all.
      let pending = null
      try { pending = JSON.parse(localStorage.getItem("sending:" + form.dataset.agent) || "null") } catch (_) {}
      if (pending?.stamp && box.value.trim() === "") { box.value = pending.text; size() }
      if (pending?.stamp || this.owed) setTimeout(() => form.requestSubmit(), 300)
    })

    // Sent is when the server says so, not when Send is pressed: until then
    // the words and files stay, and go again if the link went first.
    // Only the files the message took are let go: one given while it was
    // on its way, or not yet up when it went, stays for the next.
    this.handleEvent("sent", ({files} = {}) => {
      const sent = this.sending
      this.sending = null
      try { localStorage.removeItem("sending:" + form.dataset.agent) } catch (_) {}
      form.querySelector("[data-stamp]").value = ""
      for (const name of files || []) {
        const i = this.held.findIndex(f => f.name === name)
        if (i >= 0) this.held.splice(i, 1)
      }
      keep()
      if (sent == null) return
      const now = box.value
      box.value = now.startsWith(sent) ? now.slice(sent.length).trimStart() : (now.trim() === sent.trim() ? "" : now)
      size()
      try { box.value ? localStorage.setItem(key, box.value) : localStorage.removeItem(key) } catch (_) {}
      draftsChanged()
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
      this.give(files)
    }
    addEventListener("drop", this.dropped, true)
    // Files dropped on this agent in the left column: now, or carried here.
    const take = files => { this.give(files); box.focus() }
    form.addEventListener("loopyard:files", e => take(e.detail))
    // Carried here from a drop on this agent's row: held, and given to the
    // server with the rest when it says it is ready (`fresh`, below). Given
    // now, while the page was still being joined, the upload threw and the
    // rest of the box was never set up (no mic, no +), and `fresh` then gave
    // the same files a second time.
    if (carried?.agent === form.dataset.agent) { this.carried = carried.files; carried = null }

    // A tap anywhere else puts the keys away, as a click elsewhere does
    // with a mouse (a touch screen leaves the box in focus). A tap here; a
    // drag only when it reads back (below).
    let from = null
    this.down = e => { from = [e.clientX, e.clientY] }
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
    // Pulled up past the end of the conversation, the box opens to its two
    // lines (+, the model, Send) without the keys; reading back shuts it.
    const dropbox = form.querySelector("[data-dropbox]")
    const conversation = document.getElementById("conversation")
    const atEnd = () => conversation && conversation.scrollHeight - conversation.scrollTop - conversation.clientHeight < 4
    this.touchMove = e => {
      const y = e.touches[0]?.clientY
      if (touchY == null || y == null || form.contains(e.target)) return
      if (touchY - y > 24 && atEnd()) { touchY = null; dropbox?.setAttribute("data-open", ""); return }
      if (y - touchY < 12) return
      touchY = null
      dropbox?.removeAttribute("data-open")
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

    // + on a phone: the keys go and its sheet takes their place (as in
    // iMessage), with the place in the text kept. Leaving the sheet without
    // a file (Cancel, or a tap above it) brings the keys back there; after a
    // file is chosen the text is in focus there again.
    const menu = form.querySelector("#attach-menu")
    const close = () => menu && this.liveSocket.execJS(menu, '[["hide",{"to":"#attach-menu"}],["hide",{"to":"#attach-scrim"}]]')
    let spot = null
    const back = () => {
      if (!spot) return
      const [start, end] = spot
      spot = null
      box.focus({preventScroll: true})
      box.setSelectionRange(start, end)
    }
    // With a mouse there is no menu: + opens the system's own file panel,
    // and files can be dropped or pasted as well.
    form.querySelector("[data-attach]")?.addEventListener("click", e => {
      if (window.matchMedia("(pointer: coarse)").matches) return
      e.stopPropagation()
      menu?.querySelector("[data-choose] input[type=file]")?.click()
    })
    // The sheet moves as an iOS sheet does: up on the curve iOS sheets use,
    // after the finger 1:1 going down and grudgingly going up, and away at
    // the speed it was flicked, or back on the same curve. Only its position
    // and the shade's opacity change, which the phone's compositor does
    // without drawing the page again; nothing is laid out while it moves.
    const scrim = form.querySelector("#attach-scrim")
    const curve = "cubic-bezier(0.32, 0.72, 0, 1)"
    const phone = () => window.matchMedia("(max-width: 767px)").matches
    const place = (y, ms, ease = curve) => {
      menu.style.transition = ms ? `transform ${ms}ms ${ease}` : "none"
      scrim.style.transition = ms ? `opacity ${ms}ms ${ease}` : "none"
      menu.style.transform = y ? `translate3d(0, ${y}px, 0)` : ""
      scrim.style.opacity = String(Math.max(0, 1 - Math.max(0, y) / Math.max(1, menu.offsetHeight)))
    }
    const open = () => {
      this.liveSocket.execJS(menu, '[["show",{"to":"#attach-scrim"}],["show",{"to":"#attach-menu"}]]')
      if (!phone()) return
      menu.style.willChange = "transform"
      place(menu.offsetHeight || 300, 0)
      menu.getBoundingClientRect() // from below the screen
      requestAnimationFrame(() => place(0, 480))
    }
    // Away, at `speed` (px/ms) when flicked, then hidden; the keys come back
    // where the text was unless a file is being chosen.
    const dismiss = (speed = 0, keys = true) => {
      if (!phone()) { close(); if (keys) back(); return }
      const left = menu.offsetHeight - (parseFloat(menu.style.transform.split(",")[1]) || 0)
      const ms = speed > 0.3 ? Math.max(120, Math.min(320, left / speed)) : 320
      place(menu.offsetHeight, ms, speed > 0.3 ? "cubic-bezier(0.2, 0.6, 0.4, 1)" : curve)
      setTimeout(() => {
        close()
        menu.style.transform = menu.style.transition = menu.style.willChange = ""
        scrim.style.opacity = scrim.style.transition = ""
        if (keys) back()
      }, ms)
    }
    form.querySelector("[data-attach]")?.addEventListener("click", e => {
      if (!window.matchMedia("(pointer: coarse)").matches) return
      e.stopPropagation()
      if (getComputedStyle(menu).display !== "none") { dismiss(); return }
      if (document.activeElement !== box) { open(); return }
      // The keys go first; the sheet comes up once the page has settled.
      spot = [box.selectionStart, box.selectionEnd]
      box.blur()
      const view = window.visualViewport
      let quiet, done = false
      const go = () => {
        if (done) return
        done = true
        view?.removeEventListener("resize", wait)
        open()
      }
      const wait = () => { clearTimeout(quiet); quiet = setTimeout(go, 60) }
      view?.addEventListener("resize", wait)
      quiet = setTimeout(go, 250)
      setTimeout(go, 600)
    })
    // The shade and Cancel take it away; capture comes before LiveView's own
    // click, which would hide it at once.
    for (const el of [scrim, form.querySelector("[data-attach-cancel]")]) {
      el?.addEventListener("click", e => { e.stopPropagation(); dismiss() }, true)
    }
    let drag = null
    menu?.addEventListener("touchstart", e => {
      if (!phone()) return
      const y = e.touches[0].clientY
      drag = {y, dy: 0, samples: [[e.timeStamp, y]]}
      place(0, 0)
    }, {passive: true})
    menu?.addEventListener("touchmove", e => {
      if (!drag) return
      const y = e.touches[0].clientY
      drag.samples.push([e.timeStamp, y])
      if (drag.samples.length > 5) drag.samples.shift()
      const raw = y - drag.y
      // Down it follows the finger; up it gives way less the further it goes.
      drag.dy = raw >= 0 ? raw : -8 * Math.log1p(-raw / 8)
      place(drag.dy, 0)
    }, {passive: true})
    menu?.addEventListener("touchend", () => {
      if (!drag) return
      const {dy, samples} = drag
      drag = null
      const [[t0, y0], [t1, y1]] = [samples[0], samples[samples.length - 1]]
      const speed = (y1 - y0) / Math.max(1, t1 - t0)
      if (dy > menu.offsetHeight / 3 || (dy > 10 && speed > 0.5)) dismiss(speed)
      else place(0, 420)
    })

    menu?.addEventListener("change", e => {
      const camera = e.target.closest("[data-camera]")
      if (camera?.files.length) { this.give(camera.files); camera.value = "" }
      close()
      back()
    })

    // Typing again takes back a send that was waiting for the connection.
    box.addEventListener("input", () => this.owe(false))

    // The microphone beside Send, where an engine can hear (dictation.js).
    this.dictation = dictate({
      box,
      mic: form.querySelector("[data-mic]"),
      dropbox,
      said: form.querySelector("[data-dictation-said]"),
      agent: form.dataset.agent,
      changed: () => {
        // Words still arriving for a box whose agent was left: its page is
        // gone, and they are not this agent's draft (they were said to the
        // next one, which has them).
        if (this.gone) return
        size()
        this.owe(false)
        try { localStorage.setItem(key, box.value) } catch (_) {}
        draftsChanged()
      }
    })

    form.addEventListener("submit", (e) => {
      // Offline: the text stays where it is and is sent when the page is back.
      if (!window.liveSocket.isConnected()) {
        e.preventDefault()
        e.stopImmediatePropagation()
        this.owe(box.value.trim() !== "")
        return
      }
      this.owe(false)
      this.sending = box.value
      // One stamp per message, kept until the server says it went: a page
      // reloaded before then sends it again with the same one.
      const stampField = form.querySelector("[data-stamp]")
      let pending = null
      try { pending = JSON.parse(localStorage.getItem("sending:" + form.dataset.agent) || "null") } catch (_) {}
      const stamp = pending?.text === box.value && pending.stamp
        ? pending.stamp
        : (crypto.randomUUID ? crypto.randomUUID() : String(Date.now()) + Math.random())
      stampField.value = stamp
      try { localStorage.setItem("sending:" + form.dataset.agent, JSON.stringify({stamp, text: box.value})) } catch (_) {}
      // Everything heard so far goes with this message; listening goes on.
      this.dictation?.sent()
    }, true)
  },
  destroyed() {
    this.gone = true
    removeEventListener("drop", this.dropped, true)
    removeEventListener("pointerdown", this.down)
    removeEventListener("pointerup", this.up)
    removeEventListener("touchstart", this.touchStart)
    removeEventListener("touchmove", this.touchMove)
    this.boxSized?.disconnect()
    this.dictation?.destroy()
  },
  owe(on) {
    this.owed = on
    const word = this.el.querySelector("[data-owed]")
    if (word) word.hidden = !on
  },
  // The link went with a message on its way: it is owed, and sent again on
  // the way back, with its files given again first.
  disconnected() {
    if (this.sending != null) { this.sending = null; this.owe(this.el.querySelector("textarea").value.trim() !== "" || this.held.length > 0) }
  },
  // Back after the link went: the server's new page process says so
  // (`fresh`, above), and the files and an owed message go then.
  reconnected() {}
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
        // A link is copied as it is (`data-text`); anything else is asked of
        // the server.
        const literal = this.el.dataset.text
        const text = literal != null ? Promise.resolve(literal) : fetch(url).then((r) => r.text())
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

// SHARE A LINK. The system's share sheet with the page's address (Messages,
// Mail, AirDrop, Copy); where there is none, the address is copied.
Hooks.ShareLink = {
  mounted() {
    this.el.addEventListener("click", async () => {
      const url = this.el.dataset.url
      if (navigator.share) {
        try { await navigator.share({url}) } catch (_e) {}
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
const sharesTheMicrophone = () =>
  !!window.webkit?.messageHandlers?.shell && navigator.maxTouchPoints > 0 && dictating()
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
    this.on = e => {
      const {from, name, detail} = e.detail || {}
      if (from !== "shell" || name !== "main" || !detail?.url) return
      try { this.pushEvent("main_at", {path: new URL(detail.url).pathname}) } catch (_) {}
    }
    addEventListener("shell:message", this.on)
    // Said before this page was listening: the last word stands.
    const last = window.shellBus?.last?.main
    if (last) this.on({detail: last})
  },
  destroyed() { removeEventListener("shell:message", this.on) },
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

// The server asks for a page to be opened outside (a sign-in address): a
// link that says so is clicked, which the app takes to the system's browser
// and a browser to a new tab.
window.addEventListener("phx:open_url", ({detail}) => {
  if (!/^https:\/\//.test(detail?.url || "")) return
  const a = document.createElement("a")
  a.href = detail.url; a.target = "_blank"; a.rel = "noopener"
  a.setAttribute("data-shell", "external")
  a.hidden = true
  document.body.appendChild(a); a.click(); a.remove()
})

// What the page itself marks while dictation listens (dictation.js): the box
// listening and how loud the voice is. The server knows neither, so a change
// it sends to the box would take them away, and the box's glow with them.
const keepOnPatch = (from, to) => {
  if (from.hasAttribute?.("data-dictating")) to.setAttribute("data-dictating", "")
  const level = from.style?.getPropertyValue("--level")
  if (level) to.style.setProperty("--level", level)
}

const liveSocket = new LiveSocket("/live", Socket, {
  params: {_csrf_token: csrfToken},
  hooks: Hooks,
  dom: {onBeforeElUpdated: (from, to) => { keepOnPatch(from, to); return true }}
})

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

// Escape closes a turn or a picture opened over the conversation.
addEventListener("keydown", e => {
  if (!document.getElementById("look") || e.target.closest?.("input, textarea, select, [contenteditable]")) return
  if (e.key === "Escape" && !(e.metaKey || e.ctrlKey || e.altKey)) document.getElementById("close-turn")?.click()
})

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
