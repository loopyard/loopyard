// A machine's Terminal page (LoopyardWeb.TerminalLive): xterm.js on the
// page, its bytes over a socket of their own (LoopyardWeb.TerminalSocket),
// binary both ways. Loaded only by that page's hook (app.js), so the app's
// own JS stays as it was.
//
// One shell per open. When the link drops the page says so and offers
// Reconnect, which opens a new shell; a socket that comes back by itself
// within 30 seconds takes the same shell back (`resume`).
import {Terminal} from "../vendor/xterm/xterm.mjs"
import {FitAddon} from "../vendor/xterm/addon-fit.mjs"
import css from "../vendor/xterm/xterm.css"

const MONO = 'ui-monospace, SFMono-Regular, Menlo, Monaco, "Cascadia Code", Consolas, monospace'

// Dark whatever the page is: a terminal's programs choose their colours
// for a dark ground. The ground is the app's ink; the accent its iris.
const THEME = {
  background: "#0b0d10",
  foreground: "#e5e5e5",
  cursor: "#a78bfa",
  cursorAccent: "#0b0d10",
  selectionBackground: "#332a54",
}

function styled() {
  if (document.getElementById("xterm-css")) return
  const style = document.createElement("style")
  style.id = "xterm-css"
  style.textContent = css
  document.head.appendChild(style)
}

// The app's smallest size, as its scale says it at this width.
function fontSize() {
  const meta = parseFloat(getComputedStyle(document.documentElement).getPropertyValue("--t-meta"))
  return Number.isFinite(meta) && meta > 0 ? meta : 13
}

export function mount(el, Socket) {
  styled()
  const screen = el.querySelector("[data-screen]")
  const status = el.querySelector("[data-status]")
  const said = el.querySelector("[data-said]")
  const again = el.querySelector("[data-again]")
  const keys = el.querySelector("[data-keys]")
  const machine = el.dataset.machine

  const term = new Terminal({
    fontFamily: MONO,
    fontSize: fontSize(),
    theme: THEME,
    cursorBlink: false,
    scrollback: 5000,
    macOptionIsMeta: true,
    allowProposedApi: false,
  })
  const fit = new FitAddon()
  term.loadAddon(fit)
  term.open(screen)
  fit.fit()

  // ⌘K clears the screen and what scrolled off, as a Mac's own terminal
  // does. Nothing is sent to the shell; its prompt line stays.
  term.attachCustomKeyEventHandler((e) => {
    const k = e.metaKey && !e.ctrlKey && !e.altKey && (e.key || "").toLowerCase() === "k"
    if (!k) return true
    if (e.type === "keydown") {
      e.preventDefault()
      term.clear()
    }
    return false
  })

  const token = document.querySelector("meta[name='csrf-token']")?.getAttribute("content")
  const socket = new Socket(location.protocol === "https:" ? "/terminal/secure" : "/terminal", {
    params: {_csrf_token: token},
    longPollFallbackMs: 3000,
  })
  socket.connect()

  const encoder = new TextEncoder()
  let channel = null
  let id = null
  let over = false
  let ctrl = false

  // Shown by style, not `hidden`: a class that sets display outranks it.
  const say = (text, offer) => {
    said.textContent = text || ""
    status.style.display = text ? "" : "none"
    again.style.display = offer ? "" : "none"
  }

  const end = (text) => {
    over = true
    id = null
    if (channel) channel.leave()
    channel = null
    say(text, true)
  }

  const send = (data) => {
    if (!channel || !id) return
    if (ctrl && data.length === 1) {
      const c = data.toUpperCase().charCodeAt(0)
      if (c >= 64 && c <= 95) data = String.fromCharCode(c - 64)
      setCtrl(false)
    }
    channel.push("i", encoder.encode(data).buffer)
  }

  const open = () => {
    over = false
    id = null
    say("Opening a shell…", false)
    // Asked again at every join: a socket that came back takes the same
    // shell back; the first join opens one.
    channel = socket.channel(`terminal:${machine}`, () =>
      id ? {resume: id} : {rows: term.rows, cols: term.cols})
    const mine = channel

    mine.on("opened", (m) => {
      id = m.id
      say(null)
      term.focus()
    })
    mine.on("refused", (m) => end(m.text))
    mine.on("o", (bytes) => {
      const data = new Uint8Array(bytes)
      term.write(data, () => mine === channel && mine.push("a", {n: data.length}))
    })
    mine.on("x", (m) => end(m.status ? `The shell ended (exit ${m.status}).` : "The shell ended."))
    mine.on("e", (m) => end(m.text))
    mine.onError(() => {
      if (mine === channel && !over) say("The link to Loopyard dropped. Trying again…", true)
    })
    mine.join(20000)
      .receive("ok", (r) => { if (r && r.resumed) say(null) })
      .receive("error", (r) => end((r && r.reason) || "Could not open a terminal."))
      .receive("timeout", () => say("Loopyard is slow to answer…", true))
  }

  again.addEventListener("click", () => {
    if (channel) channel.leave()
    channel = null
    term.write("\r\n")
    open()
  })

  term.onData(send)
  term.onBinary((data) => {
    if (channel && id) channel.push("i", Uint8Array.from(data, (c) => c.charCodeAt(0)).buffer)
  })
  term.onResize(({rows, cols}) => {
    if (channel && id) channel.push("r", {rows, cols})
  })

  // A phone's keyboard has no Esc, Tab, Ctrl or arrows.
  const setCtrl = (on) => {
    ctrl = on
    keys?.querySelector("[data-key='ctrl']")?.setAttribute("aria-pressed", String(on))
  }
  keys?.addEventListener("click", (e) => {
    const b = e.target.closest("button[data-key]")
    if (!b) return
    e.preventDefault()
    const k = b.dataset.key
    const app = term.modes.applicationCursorKeysMode
    const arrows = {up: "A", down: "B", right: "C", left: "D"}
    if (k === "ctrl") setCtrl(!ctrl)
    else if (k === "esc") send("\x1b")
    else if (k === "tab") send("\t")
    else if (arrows[k]) send((app ? "\x1bO" : "\x1b[") + arrows[k])
    term.focus()
  })

  const resized = new ResizeObserver(() => {
    try { fit.fit() } catch (_) { /* not laid out */ }
  })
  resized.observe(screen)

  open()

  return {
    destroy() {
      resized.disconnect()
      if (channel) channel.leave()
      socket.disconnect()
      term.dispose()
    },
  }
}

window.LoopyardTerminal = {mount}
