// Dictation in this app: Hyperkit's dictation extension (its page module,
// `hyperkit/elixir/priv/static/dictation.js`; Hyperkit docs/extensions.md)
// does the hearing, the box and the choice of microphone. What is this
// app's own is here: the left column's marks (the agent being spoken to,
// drafts not sent), words said while no box is showing going on into the
// last agent's draft, the words a model may not know, and the menu's look.

import {dictate as hyperkitDictate, engine} from "hyperkit/elixir/priv/static/dictation.js"

export {engine}

// DICTATION IS THE PERSON'S, NOT ONE CONVERSATION'S: it goes on as they move
// from one agent to another, and the words go to whichever message box is in
// front of them. In the left column, the agent being spoken to shows a
// microphone; a press on it stops listening. Which agent that is is kept
// where every page of the app can read it (each screen of the phone app is
// a page of its own), and drawn by a rule naming its row.
const HERE = "loopyard:dictating"
let hereRule = null
// Agents with words in their box not yet sent: each draft is kept under
// `draft:<agent>` (app.js), and the left column marks them, so a person who
// talked into one and moved on can see where they left words.
const drafted = () => {
  const ids = []
  try {
    for (let i = 0; i < localStorage.length; i++) {
      const key = localStorage.key(i)
      if (key?.startsWith("draft:") && (localStorage.getItem(key) || "").trim()) ids.push(key.slice(6))
    }
  } catch (_e) {}
  return ids
}
let hereNow = null
const drawHere = agent => {
  hereNow = agent
  if (!hereRule) {
    hereRule = document.createElement("style")
    document.head.append(hereRule)
  }
  const rules = drafted().map(id => `[data-draft-mark="${CSS.escape(id)}"] { display: inline-flex !important; }`)
  // The agent being spoken to shows the microphone instead.
  // Its whole row is tinted in the voice colour (`--listening-row` in
  // app.css), so the one hearing the person is plain at a glance.
  if (agent) rules.push(
    `[data-dictation-mark="${CSS.escape(agent)}"] { display: inline-flex !important; }`,
    `[data-draft-mark="${CSS.escape(agent)}"] { display: none !important; }`,
    `[data-drop-agent="${CSS.escape(agent)}"] { background-color: var(--listening-row) !important; }`)
  const text = rules.join("\n")
  if (hereRule.textContent !== text) hereRule.textContent = text
}
// A draft written or cleared (app.js): the marks drawn again.
export const draftsChanged = () => drawHere(hereNow)
const markHere = agent => {
  try { agent ? localStorage.setItem(HERE, agent) : localStorage.removeItem(HERE) } catch (_e) {}
  drawHere(agent)
}
const storedHere = () => { try { return localStorage.getItem(HERE) } catch (_e) { return null } }
if (typeof window !== "undefined" && typeof document !== "undefined") {
  drawHere(storedHere())
  // Another page (another screen of the app) changed it.
  addEventListener("storage", e => {
    if (e.key === HERE) drawHere(e.newValue)
    else if (e.key?.startsWith("draft:")) drawHere(hereNow)
  })
  // Back in view: drawn again, and cleared if nothing is listening.
  addEventListener("shell:dictation", e => {
    if (e.detail.type !== "shown") return
    if (e.detail.state === "idle") markHere(null)
    else drawHere(storedHere())
  })
  // Each screen of the phone app is a page of its own, kept alive while
  // another is in front, and a draft sent or cleared on one is not always
  // told to the others (a storage event does not reliably cross from one web
  // view to another). So the marks are read again from what is kept whenever
  // this page is looked at or touched, and every few seconds while it is in
  // view: a left column kept from before showed dots for drafts long sent.
  // Reading a handful of keys is cheap, and the rule is only rewritten when
  // it changes.
  const fresh = () => drawHere(hereNow)
  addEventListener("pageshow", fresh)
  addEventListener("focus", fresh)
  addEventListener("pointerdown", fresh, {capture: true, passive: true})
  document.addEventListener("visibilitychange", () => { if (!document.hidden) fresh() })
  setInterval(() => { if (!document.hidden) fresh() }, 3000)
  // A mark left by a session that is over (the app was closed mid-way).
  const using = engine()
  // The mark is cleared by the page a session ends on, which may not be
  // this one (or may be gone): every page checks it against the app's own
  // word whenever it could be stale (never on a clock: each question costs
  // the app a look at its speech models, and a poll from every page of a
  // Mac app's windows piled up until it froze).
  const reconcile = () => {
    if (!storedHere() || !using?.running) return
    using.running().then(on => { if (!on) markHere(null) }).catch(() => {})
  }
  reconcile()
  addEventListener("focus", reconcile)
  addEventListener("pageshow", reconcile)
  document.addEventListener("visibilitychange", () => { if (document.visibilityState === "visible") reconcile() })
  addEventListener("phx:page-loading-stop", reconcile)

  // A press on the microphone in the left column stops listening, and does
  // not open the row it is in. Taken before anything else sees the press.
  addEventListener("click", e => {
    const mark = e.target.closest?.("[data-dictation-mark]")
    if (!mark) return
    e.preventDefault()
    e.stopImmediatePropagation()
    window.shellDictation?.stop()
    markHere(null)
  }, true)
}

// Words a model may not know, which the person is likely to say here.
const VOCABULARY = ["Loopyard", "Claude", "Codex", "LiveView", "Phoenix", "Elixir", "Hyperkit", "Tailwind", "SwiftUI", "Xcode", "TestFlight", "GitHub", "Docker", "repo", "PR"]

// Words said while the page shows no message box (a machine's page, the
// settings) go on into the draft of the agent they were being said to,
// the last page that could take them, until a page that can (one with a
// box) takes the session. A page without a box never takes it, and never
// ends it: the microphone is not switched off by looking at something.
let keeping = null
const stopKeeping = () => { keeping?.session.detach(); keeping = null }
const keepFor = ({agent, base, lastFinal, lastVolatile}) => {
  stopKeeping()
  const using = engine()
  if (!agent || !using?.attach) return
  const count = text => (text.match(/\S+/g) || []).length
  const past = (text, n) => {
    const re = /\S+/g
    let m, end = 0
    for (let i = 0; i < n && (m = re.exec(text)); i++) end = re.lastIndex
    return text.slice(end)
  }
  // What the box already holds is not said again: the settled words, and
  // the guess shown at the time, once it settles.
  let skipFinal = lastFinal.length, skipWords = count(lastVolatile)
  const write = (final, volatile) => {
    let settled = final.slice(skipFinal)
    if (skipWords && count(settled) >= skipWords) {
      skipFinal = final.length - past(settled, skipWords).length
      skipWords = 0
      settled = final.slice(skipFinal)
    }
    const text = (skipWords ? past(settled + volatile, skipWords) : settled + volatile).trim()
    const gap = base && text && !/\s$/.test(base) ? " " : ""
    try { localStorage.setItem("draft:" + agent, base + gap + text) } catch (_e) {}
    drawHere(hereNow)
  }
  const me = {agent}
  me.session = using.attach(e => {
    if (keeping !== me) return
    if (e.type === "transcript") write(e.final || "", e.volatile || "")
    else if (e.type === "handoff") stopKeeping()
    else if (e.type === "end") {
      if (e.reason !== "cancelled" && e.text != null) write(e.text, "")
      stopKeeping()
      markHere(null)
    }
  })
  keeping = me
}

// The microphone menu, in this app's look (Tailwind; app.css styles the
// meter and the connecting line).
const PICKER_CLASSES = {
  menu: "mic-menu z-50 max-h-[60vh] w-[22rem] max-w-[calc(100vw-16px)] overflow-y-auto rounded-xl p-1 bg-white shadow-xl shadow-black/20 ring-1 ring-black/15 dark:bg-neutral-800 dark:shadow-black/60 dark:ring-white/20",
  heading: "placard px-3 pb-1 pt-2",
  choice: "mic-choice focus-ring flex min-h-14 w-full items-center gap-3 rounded-lg px-3 text-left text-body md:min-h-11",
  chosen: "font-semibold",
  icon: "h-5 w-5 flex-none",
  name: "flex min-w-0 flex-1 flex-col [&>*]:truncate",
  note: "text-meta font-normal text-neutral-500 dark:text-neutral-400",
  connecting: "mic-connecting text-meta font-normal",
  meter: "mic-meter",
  tick: "w-4 flex-none text-center"
}

// Where there is no engine (a browser) on a device the app runs on, the
// microphone shows crossed out, and a press on it opens this page in the
// app (loopyard://open?url=…), where dictation is. Nothing a page can do
// tells whether the app opened, so there is no guessing and no redirect:
// a line under the box names where to get it, should nothing happen.
const APPLE = /iPhone|iPad|Macintosh/.test(navigator.userAgent)
const elsewhere = ({mic, box}) => {
  const none = {sent() {}, destroy() {}}
  if (!mic || !APPLE || /LoopyardShell/.test(navigator.userAgent)) return none
  const note = box?.form?.querySelector("[data-dictation-app]")
  const label = "Dictate in the Loopyard app"
  mic.hidden = false
  mic.dataset.elsewhere = ""
  mic.title = label
  mic.setAttribute("aria-label", label)
  let hide = null
  const open = () => {
    location.href = "loopyard://open?url=" + encodeURIComponent(location.href)
    if (!note) return
    note.hidden = false
    clearTimeout(hide)
    hide = setTimeout(() => { note.hidden = true }, 12000)
  }
  mic.addEventListener("click", open)
  return {sent() {}, destroy() { mic.removeEventListener("click", open); clearTimeout(hide) }}
}

// The message box of one agent: the extension's box, with this app's marks
// and drafts.
export const dictate = ({agent, ...opts}) => !engine() ? elsewhere(opts) : hyperkitDictate({
  ...opts,
  vocabulary: VOCABULARY,
  pickerClasses: PICKER_CLASSES,
  onListening: () => { if (agent) markHere(agent) },
  onEnd: () => markHere(null),
  // Going to another page while talking: what is said goes on into this
  // agent's draft until a page with a box takes the session.
  onLeave: state => keepFor({agent, ...state}),
  // Back at the agent whose draft kept the words said elsewhere: the box
  // shows them before it takes the session.
  onTake: ({fresh}) => {
    if (!fresh && keeping?.agent === agent) {
      try { opts.box.value = localStorage.getItem("draft:" + agent) || opts.box.value } catch (_e) {}
      opts.changed?.()
    }
    stopKeeping()
  }
})
