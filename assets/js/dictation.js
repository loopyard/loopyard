// Speech to text for the message box.
//
// An ENGINE does the hearing; the message box only knows engines by this
// shape, so where the words are heard (the device, the browser, the server)
// is a choice among engines and never a change to the box:
//
//   {id, label, available(), start(opts, emit) -> {stop(), cancel(), detach()}}
//
// and it emits, whatever it is:
//
//   {type: "state", state}        preparing | downloading | listening | stopping
//   {type: "transcript", final, volatile}
//                                 final: all it has settled on this session;
//                                 volatile: its guess at what follows, which
//                                 the next transcript replaces
//   {type: "level", level}        0 (quiet) to 1, about 20 a second
//   {type: "error", code, message}
//   {type: "end", text, reason}   the session is over
//
// Today there is one engine: the app's own (Hyperkit's
// `window.shellDictation`, protocol "Dictation"), which hears on the device
// with Apple's speech models. No audio reaches the server. A browser's Web
// Speech, Android's recognizer, or a server engine is one more entry in
// ENGINES; the person's pick is kept under PICKED.

import {micPicker} from "./mic_picker"

const device = {
  id: "device",
  label: "On this device",
  available: () => !!window.shellDictation,
  // Hears what a session says, whoever started it.
  attach(emit) {
    const heard = e => {
      const d = e.detail
      if (d.type === "status") return
      emit(d.type === "transcript" ? {type: "transcript", final: d.final, volatile: d.volatile} : d)
      // The answer `running` keeps for a few seconds is stale now.
      if (d.type === "end" || (d.type === "state" && d.state === "listening")) asked = null
      if (d.type === "end") detach()
    }
    const detach = () => removeEventListener("shell:dictation", heard)
    addEventListener("shell:dictation", heard)
    return {
      stop: () => window.shellDictation.stop(),
      cancel: () => window.shellDictation.cancel(),
      detach
    }
  },
  start(opts, emit) {
    // A start makes any kept answer to "is one running?" stale: leaving the
    // page within a few seconds read "no", cleared the mark and left the
    // session with no page.
    asked = null
    const session = this.attach(emit)
    window.shellDictation.start(opts)
    return session
  },
  // Takes a session another page has, so its words come here (the app's
  // own: one session follows the person from screen to screen).
  claim: () => window.shellDictation.claim?.(),
  // What is said to this page while it has no session: its screen is back
  // in view (`shown`), with whether one is running anywhere.
  watch(fn) {
    const told = e => { if (e.detail.type === "shown") fn(e.detail) }
    addEventListener("shell:dictation", told)
    return () => removeEventListener("shell:dictation", told)
  },
  // Whether a session is going on that this page did not start: one begun
  // before the page was loaded again (the phone dropped it while asleep).
  // Asking costs the app a look at the device's speech models, so pages
  // share one answer for a few seconds; a press asks afresh.
  running(fresh = false) {
    const now = Date.now()
    if (!fresh && asked && now - askedAt < 5000) return asked
    askedAt = now
    asked = window.shellDictation.status().then(s => s.state === "listening")
    asked.catch(() => { asked = null })
    return asked
  }
}
let asked = null, askedAt = 0

export const ENGINES = [device]
const PICKED = "loopyard:dictation"

// The engine to use here: the one the person picked, if it is here, or the
// first that is.
export const engine = () => {
  let wanted = null
  try { wanted = localStorage.getItem(PICKED) } catch (_e) {}
  const here = ENGINES.filter(e => e.available())
  return here.find(e => e.id === wanted) || here[0] || null
}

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

// A short chime, so where listening stands can be heard without looking:
// rising as it starts; one light tick as it follows the person to another
// agent (still listening, now here); falling and ringing out as it stops,
// an end. The sound output is opened by the press on the
// microphone (a browser allows sound only after one), and suspended again
// once the chime has played: left running it holds the speakers open.
let ears = null, hush = null
const prime = () => {
  try {
    ears = ears || new (window.AudioContext || window.webkitAudioContext)()
    if (ears.state === "suspended") ears.resume()
  } catch (_e) { ears = null }
}
// Each note: frequency, when (s), loudness, how long it rings (s).
const CHIMES = {
  on: [[659.25, 0, 0.12, 0.16], [987.77, 0.09, 0.12, 0.16]],
  switch: [[1318.51, 0, 0.05, 0.09]],
  off: [[987.77, 0, 0.11, 0.14], [659.25, 0.08, 0.11, 0.14], [493.88, 0.16, 0.12, 0.42]]
}
const chime = kind => {
  if (!ears) return
  if (ears.state === "suspended") ears.resume()
  clearTimeout(hush)
  const now = ears.currentTime + 0.01
  for (const [freq, at, loud, ring] of CHIMES[kind]) {
    const tone = ears.createOscillator(), gain = ears.createGain()
    tone.type = "sine"
    tone.frequency.value = freq
    // Up in 10 ms and down to silence before it stops, so nothing clicks.
    gain.gain.setValueAtTime(0, now + at)
    gain.gain.linearRampToValueAtTime(loud, now + at + 0.01)
    gain.gain.exponentialRampToValueAtTime(0.0001, now + at + ring)
    tone.connect(gain).connect(ears.destination)
    tone.start(now + at)
    tone.stop(now + at + ring + 0.02)
  }
  hush = setTimeout(() => ears?.suspend(), 1500)
}

// Words a model may not know, which the person is likely to say here.
const VOCABULARY = ["Loopyard", "Claude", "Codex", "LiveView", "Phoenix", "Elixir", "Hyperkit", "Tailwind", "SwiftUI", "Xcode", "TestFlight", "GitHub", "Docker", "repo", "PR"]

// Wires the microphone button to the message box. The words go in where the
// cursor was, the settled ones kept and the guess after them replaced as it
// improves. While it listens the words are drawn over the box, which holds
// the same text unseen: each new piece fades in from the accent, and the
// guess not yet settled shows lighter, so what is being heard reads as
// heard. The box keeps its end in view. Editing it keeps listening: the
// next words go where the cursor is. A send
// keeps listening: what was sent leaves the box and what is said next
// starts the next message. Returns `sent()`, for the box to call as it
// sends, and `destroy()`.
// Words said while the page shows no message box (a machine's page, the
// settings) go on into the draft of the agent they were being said to,
// the last page that could take them, until a page that can (one with a
// box) takes the session. A page without a box never takes it, and never
// ends it: the microphone is not switched off by looking at something.
let keeping = null
// Which box holds the session on this page, if any (one at a time).
let holder = null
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

export const dictate = ({box, mic, dropbox, said, changed, agent}) => {
  const me = {}
  const using = engine()
  if (!mic || !using) return {sent() {}, destroy() {}}
  mic.hidden = false
  mic.title = mic.dataset.labelStart
  const picker = using.id === "device"
    ? micPicker({mic, pick: mic.parentElement?.querySelector("[data-mic-pick]")})
    : null

  let session = null, before = "", after = "", gap = "", quietTimer = null
  // What the engine has said this session, and how much of it was sent
  // already: the settled text up to `skipFinal`, and `skipWords` words of
  // the guess that came after it, which the engine settles on later
  // (perhaps a little differently, so they are counted, not matched).
  let lastFinal = "", lastVolatile = "", skipFinal = 0, skipWords = 0
  // The words heard, as the pieces they came in: each its text and when it
  // came, so a piece keeps fading in across the next redraw.
  let pieces = [], words = "", settledTo = 0, listening = false

  // The drawing over the box, made once, inside the part LiveView leaves
  // alone (`#composer-box`).
  const layer = document.createElement("div")
  layer.setAttribute("data-box-mirror", "")
  layer.setAttribute("aria-hidden", "true")
  layer.hidden = true
  box.parentElement.style.position = "relative"
  box.after(layer)
  const COPIED = ["fontFamily", "fontSize", "fontWeight", "fontStyle", "letterSpacing", "wordSpacing", "lineHeight",
    "paddingTop", "paddingRight", "paddingBottom", "paddingLeft", "borderTopWidth", "borderLeftWidth", "textAlign", "textIndent", "tabSize"]
  const fit = () => {
    const style = getComputedStyle(box)
    for (const key of COPIED) layer.style[key] = style[key]
    layer.style.top = box.offsetTop + "px"
    layer.style.left = box.offsetLeft + "px"
    layer.style.width = box.clientWidth + "px"
    layer.style.height = box.clientHeight + "px"
    layer.scrollTop = box.scrollTop
  }
  // The drawing is sized to the box whenever the box changes size, not only
  // when words come: a box measured before the page had laid out (a page
  // picking up a session as it loads) would otherwise keep a drawing a
  // letter wide, one letter to a line, spilling out under the box.
  const sized = typeof ResizeObserver === "function" ? new ResizeObserver(() => { if (!layer.hidden) fit() }) : null
  sized?.observe(box)

  // The box's ends fade when there is more past them, so a line is never
  // seen cut in half at the edge.
  const edges = () => {
    const more = box.scrollHeight - box.clientHeight > 1
    const top = more && box.scrollTop > 1
    const bottom = more && box.scrollHeight - box.clientHeight - box.scrollTop > 1
    const clip = [top && "top", bottom && "bottom"].filter(Boolean).join(" ")
    for (const el of [box, layer]) {
      if (clip) el.setAttribute("data-clip", clip)
      else el.removeAttribute("data-clip")
    }
    layer.scrollTop = box.scrollTop
  }
  box.addEventListener("scroll", edges, {passive: true})
  box.addEventListener("input", edges)
  edges()

  const show = state => {
    const was = listening
    listening = state === "listening"
    if (listening && !was) {
      // Picked up from another agent's box: it never stopped, so the
      // lighter tick, not the start.
      // On a phone, no tick: there the page's sound shares the app's audio
      // session with the microphone, and a sound played mid-session can
      // move the session to playing only, which stops what it hears.
      if (!arriving) chime("on")
      else if (!window.matchMedia("(pointer: coarse)").matches) chime("switch")
      arriving = false
    }
    mic.dataset.state = state
    const on = state !== "idle"
    mic.setAttribute("aria-pressed", on ? "true" : "false")
    mic.setAttribute("aria-label", on ? mic.dataset.labelStop : mic.dataset.labelStart)
    mic.title = on ? mic.dataset.labelStop : mic.dataset.labelStart
    if (on && agent) markHere(agent)
    // Keeps the row with the button open while listening, keys or none.
    if (on) dropbox?.setAttribute("data-dictating", "")
    else dropbox?.removeAttribute("data-dictating")
    if (!on) loud(0)
    // The dots after the words come and go with listening.
    if (session && was !== listening) render()
  }

  // How loud the voice is, for the microphone, the box's edge and the cursor.
  // The engine's level is small for ordinary speech (a few hundredths), so
  // it is lifted on a curve: talking moves things, and silence is still.
  // Eased toward each new reading, quickly up and slowly down, so it
  // breathes rather than flickers.
  let shown = 0, hushTimer = null
  // Hearing a voice, or not. In silence (a pause to think, or a muted
  // microphone) everything settles and dims, still there, dozing; a voice
  // wakes it. Nothing is said in words: a pause is not a fault.
  const hearing = on => {
    for (const el of [mic, dropbox, document.documentElement]) {
      if (!el) continue
      if (on) el.setAttribute("data-hearing", "")
      else el.removeAttribute("data-hearing")
    }
  }
  const loud = raw => {
    // A voice is heard while loud readings keep coming; silence is their
    // stopping, whether quiet readings come instead or none at all.
    if (raw > 0.02) {
      hearing(true)
      clearTimeout(hushTimer)
      hushTimer = setTimeout(() => hearing(false), 700)
    }
    const target = raw <= 0 ? 0 : Math.min(1, Math.sqrt(raw) * 2.2)
    shown += (target - shown) * (target > shown ? 0.6 : 0.25)
    if (raw <= 0) shown = 0
    const level = shown.toFixed(3)
    mic.style.setProperty("--level", String(level))
    layer.style.setProperty("--level", String(level))
    dropbox?.style.setProperty("--level", String(level))
    // The microphone in the left column, where it is on this page.
    document.documentElement.style.setProperty("--voice-level", String(level))
  }

  const tell = message => {
    if (!said) return
    said.textContent = message
    said.hidden = !message
    clearTimeout(quietTimer)
    if (message) quietTimer = setTimeout(() => { said.hidden = true }, 6000)
  }

  const DROP = 280
  // A piece of the heard words: plain once it has landed; while new, each
  // word its own element dropping in after the one before it.
  const span = (text, guess, age) => {
    const wrap = document.createElement("span")
    if (guess) wrap.className = "guess"
    const parts = text.split(/(\s+)/)
    // One word at a time, about as fast as speech; a long burst faster, so
    // the last of it lands within half a second.
    const many = parts.filter(p => p && !/^\s/.test(p)).length
    const stagger = Math.min(70, 450 / Math.max(1, many))
    if (age >= DROP + stagger * many) { wrap.textContent = text; return wrap }
    let i = 0
    for (const part of parts) {
      if (!part) continue
      if (/^\s/.test(part)) { wrap.append(part); continue }
      const word = document.createElement("span")
      word.className = "word"
      word.textContent = part
      const into = age - stagger * i++
      if (into < DROP) {
        word.classList.add("in")
        word.style.animationDelay = -into + "ms"
      }
      wrap.append(word)
    }
    return wrap
  }

  // A cursor after the last word that stretches and glows with the voice:
  // it is listening, and more is coming.
  const coming = () => {
    const el = document.createElement("span")
    el.className = "coming"
    el.append(document.createElement("i"))
    return el
  }

  // The heard words, in pieces, drawn over the box.
  const draw = tail => {
    const now = performance.now()
    const parts = [document.createTextNode(before + (words ? gap : ""))]
    let at = 0
    for (const piece of pieces) {
      const end = at + piece.text.length
      // A piece split where the settled words end and the guess begins.
      const cut = Math.min(Math.max(settledTo, at), end)
      if (cut > at) parts.push(span(piece.text.slice(0, cut - at), false, now - piece.at))
      if (end > cut) parts.push(span(piece.text.slice(cut - at), true, now - piece.at))
      at = end
    }
    if (listening) parts.push(coming())
    // A text ending in a new line needs something after it to be a line.
    parts.push(document.createTextNode(tail + after + "​"))
    layer.replaceChildren(...parts)
  }

  const render = () => {
    // New words while the person was editing: the drawing comes back.
    if (session && words && layer.hidden) {
      layer.hidden = false
      box.setAttribute("data-heard", "")
    }
    const tail = words && after && !/^[\s.,;:!?)]/.test(after) ? " " : ""
    box.value = before + (words ? gap + words + tail : "") + after
    const at = (before + (words ? gap + words : "")).length
    box.setSelectionRange(at, at)
    changed()
    // Follows the words: the end of what is heard stays in view.
    box.scrollTop = box.scrollHeight
    if (session) {
      fit()
      draw(tail)
    }
    edges()
  }

  // `settled` of `text` is what the engine will not take back.
  const aim = (text, settled) => {
    const lead = text.length - text.replace(/^\s+/, "").length
    text = text.slice(lead)
    settledTo = Math.max(0, settled - lead)
    // What stayed the same keeps its pieces (and their fading); what
    // changed or came is one new piece.
    let same = 0
    while (same < words.length && same < text.length && words[same] === text[same]) same++
    const kept = []
    let at = 0
    for (const piece of pieces) {
      if (at >= same) break
      const take = Math.min(piece.text.length, same - at)
      kept.push(take === piece.text.length ? piece : {text: piece.text.slice(0, take), at: piece.at})
      at += take
    }
    // Nothing new (the engine said again what it had): the box, and any
    // selection the person is making in it, is left alone.
    if (text === words && same === words.length) return
    if (text.length > same) kept.push({text: text.slice(same), at: performance.now()})
    pieces = kept
    words = text
    render()
  }

  // The first `n` words of `text` gone, and where the rest begins.
  const past = (text, n) => {
    const re = /\S+/g
    let m, end = 0
    for (let i = 0; i < n && (m = re.exec(text)); i++) end = re.lastIndex
    return text.slice(end)
  }
  const count = text => (text.match(/\S+/g) || []).length

  const heard = (final, volatile) => {
    lastFinal = final
    lastVolatile = volatile
    let settled = final.slice(skipFinal)
    // Once the words sent from the guess have settled, they are part of
    // what was sent for good.
    if (skipWords && count(settled) >= skipWords) {
      skipFinal = final.length - past(settled, skipWords).length
      skipWords = 0
      settled = final.slice(skipFinal)
    }
    const text = skipWords ? past(settled + volatile, skipWords) : settled + volatile
    const dropped = settled.length + volatile.length - text.length
    aim(text, Math.max(0, settled.length - dropped))
  }

  let stopTimer = null
  const finish = () => {
    clearTimeout(stopTimer)
    if (holder === me) holder = null
    if (session) chime("off")
    if (session) markHere(null)
    session?.detach()
    session = null
    layer.hidden = true
    layer.replaceChildren()
    box.removeAttribute("data-heard")
    show("idle")
  }

  const start = () => {
    stopKeeping()
    holder = me
    tell("")
    const value = box.value
    const from = box.selectionStart ?? value.length, to = box.selectionEnd ?? value.length
    before = value.slice(0, from)
    after = value.slice(to)
    gap = before && !/\s$/.test(before) ? " " : ""
    lastFinal = lastVolatile = words = ""
    pieces = []
    skipFinal = skipWords = settledTo = 0
    layer.hidden = false
    fit()
    box.setAttribute("data-heard", "")
    show("preparing")
    session = using.start({vocabulary: VOCABULARY}, hear)
  }

  const hear = e => {
    if (!session) return
    if (e.type === "handoff") return letGo()
    if (e.type === "claimed") {
      // What was heard before this page took it was another page's.
      adopted = false
      skipFinal = (e.final || "").length
      skipWords = count(e.volatile || "")
      lastFinal = e.final || ""
      lastVolatile = e.volatile || ""
      show(e.state === "idle" ? "idle" : e.state)
      return
    }
    if (e.type === "state") show(e.state === "idle" ? "idle" : e.state)
    else if (e.type === "transcript") {
      // Picked up mid-session: what was heard before is in the draft.
      if (adopted) { adopted = false; skipFinal = (e.final || "").length }
      heard(e.final || "", e.volatile || "")
    }
    else if (e.type === "level") loud(e.level)
    else if (e.type === "error") {
      // Listening already, for another page: this page takes it instead.
      if (e.code === "busy") { session.detach(); session = null; adopt(); return }
      tell(e.message || "Dictation stopped.")
    }
    else if (e.type === "end") {
      // A session that ended on its own keeps what it settled on.
      if (e.reason !== "cancelled" && e.text != null) heard(e.text, "")
      finish()
    }
  }

  // A page loaded again while a session went on (a phone asleep can drop
  // the page and load it afresh): it takes the session up where it is,
  // after the draft it kept, rather than leave it talking to nobody.
  let adopted = false, arriving = false
  const adopt = () => {
    if (session) return
    // Back at the agent whose draft kept the words said elsewhere: the box
    // shows them before it takes the session.
    if (keeping) {
      if (keeping.agent === agent) {
        try { box.value = localStorage.getItem("draft:" + agent) || box.value } catch (_e) {}
        changed()
      }
      stopKeeping()
    }
    holder = me
    before = box.value
    after = ""
    gap = before && !/\s$/.test(before) ? " " : ""
    lastFinal = lastVolatile = words = ""
    pieces = []
    skipFinal = skipWords = settledTo = 0
    adopted = true
    arriving = true
    layer.hidden = false
    fit()
    box.setAttribute("data-heard", "")
    session = using.attach(hear)
    show("listening")
    using.claim?.()
    // Arrived at this agent while talking: its box takes the keys, so an
    // edit lands here (and Backspace is not the app's "back").
    if (!window.matchMedia("(pointer: coarse)").matches && !document.activeElement?.closest?.("input, textarea, select, [contenteditable]")) {
      box.focus({preventScroll: true})
      box.setSelectionRange(box.value.length, box.value.length)
    }
  }
  using.running?.().then(on => { if (on) adopt() }).catch(() => {})
  // This page's screen back in view while a session runs elsewhere: it is
  // the one in front now, so the words come here.
  const unwatch = using.watch?.(d => { if (!session && d.state === "listening") adopt() })

  // Another page has the session now (or this one is going): it lets go
  // without stopping it, and keeps what it heard, which is in its draft.
  const letGo = () => {
    if (!session) return
    if (holder === me) holder = null
    session.detach()
    session = null
    layer.hidden = true
    layer.replaceChildren()
    box.removeAttribute("data-heard")
    listening = false
    mic.dataset.state = "idle"
    mic.setAttribute("aria-pressed", "false")
    mic.setAttribute("aria-label", mic.dataset.labelStart)
    mic.title = mic.dataset.labelStart
    dropbox?.removeAttribute("data-dictating")
    loud(0)
  }

  // Back from the background or a locked screen: drawn again, in case the
  // page was not while it was away.
  const back = () => {
    if (document.visibilityState !== "visible") return
    if (session) render()
    else catchUp()
  }
  // Whether a session is running somewhere, and if so, it comes here: this
  // page is the one in front. Asked when the page comes back into view and
  // when the microphone is pressed, not left to the app to say.
  const catchUp = () => using.running?.().then(on => { if (on && !session) adopt() }).catch(() => {})
  addEventListener("focus", back)
  document.addEventListener("visibilitychange", back)
  addEventListener("pageshow", back)

  // The box is being sent: everything heard so far is in it, and goes with
  // it. Listening goes on, into an empty box.
  const sent = () => {
    if (!session) return
    skipFinal = lastFinal.length
    skipWords = count(lastVolatile)
    before = after = gap = words = ""
    pieces = []
    settledTo = 0
    layer.replaceChildren()
  }

  const press = () => {
    prime()
    if (session) {
      session.stop()
      show("stopping")
      // The end may never come here: the session's words (and so its end)
      // may have gone to another page, or the app may have let it go. A
      // stop with no answer lets go here, as typing in the box always has,
      // so the microphone is never left dead.
      clearTimeout(stopTimer)
      stopTimer = setTimeout(() => { if (session && mic.dataset.state === "stopping") finish() }, 2500)
      return
    }
    // Listening already for another agent's page: the press brings it here.
    if (!using.running) return start()
    using.running(true).then(on => {
      if (session) return
      if (on) adopt()
      else start()
    }).catch(() => { if (!session) start() })
  }
  mic.addEventListener("click", press)
  // With a keyboard, the box keeps the focus while listening, so Enter
  // sends and Escape stops. Not on a touch screen: the keys would come up.
  const refocus = () => {
    if (!window.matchMedia("(pointer: coarse)").matches) box.focus({preventScroll: true})
  }
  mic.addEventListener("click", refocus)
  // The person edits while it listens (selects a word, deletes, types):
  // listening goes on. The box shows its own text and cursor while they do,
  // what they did stands, and the next words go where the cursor is then.
  // What was heard up to now is in the box and is not said again.
  const editing = () => {
    if (!session || layer.hidden) return
    layer.hidden = true
    box.removeAttribute("data-heard")
  }
  const typed = () => {
    if (!session) return
    editing()
    skipFinal = lastFinal.length
    skipWords = count(lastVolatile)
    rebase()
  }
  // Where the next words go: the cursor, or over what is selected.
  const rebase = () => {
    const value = box.value
    const from = box.selectionStart ?? value.length, to = box.selectionEnd ?? value.length
    before = value.slice(0, from)
    after = value.slice(to)
    gap = before && !/\s$/.test(before) ? " " : ""
    words = ""
    pieces = []
    settledTo = 0
  }
  const pointing = () => editing()
  const keyed = e => {
    if (["Enter", "Escape", "Shift", "Meta", "Control", "Alt"].includes(e.key)) return
    editing()
  }
  // A cursor moved (an arrow, a click) without an edit: the next words go there.
  const moved = () => {
    if (!session || !layer.hidden || document.activeElement !== box) return
    skipFinal = lastFinal.length
    skipWords = count(lastVolatile)
    rebase()
  }
  box.addEventListener("input", typed)
  box.addEventListener("pointerdown", pointing)
  box.addEventListener("keydown", keyed)
  document.addEventListener("selectionchange", moved)
  const key = e => { if (e.key === "Escape" && session) { e.preventDefault(); press() } }
  box.addEventListener("keydown", key)
  // Talking with hands on the keys, Enter sends, wherever the focus went
  // (a click on the microphone takes it off the box): the box's own Enter
  // where it is in the box, this one anywhere else but another field.
  const enter = e => {
    if (!session || e.isComposing || e.defaultPrevented || e.target === box) return
    if (e.target !== mic && e.target.closest?.("input, textarea, select, [contenteditable], button, a, [role=menu]")) return
    if (e.key === "Enter" && !e.shiftKey && !e.altKey) {
      e.preventDefault()
      box.form?.requestSubmit()
      return
    }
    // Keys meant for the box while the focus is elsewhere (a click on the
    // page): it takes them. A letter goes on into it; Backspace only brings
    // the focus, never the app's "back".
    if (e.metaKey || e.ctrlKey) return
    if (e.key === "Backspace" || e.key === "Delete") {
      e.preventDefault()
      box.focus({preventScroll: true})
    } else if (e.key.length === 1) {
      box.focus({preventScroll: true})
    }
  }
  addEventListener("keydown", enter)

  return {
    sent,
    destroy() {
      // Going to another page: listening goes on. Its words keep coming to
      // this agent's draft until a page with a box takes them.
      if (session && listening && holder === me) keepFor({agent, base: box.value, lastFinal, lastVolatile})
      letGo()
      unwatch?.()
      picker?.destroy()
      clearTimeout(quietTimer)
      mic.removeEventListener("click", press)
      mic.removeEventListener("click", refocus)
      removeEventListener("keydown", enter)
      box.removeEventListener("input", typed)
      box.removeEventListener("pointerdown", pointing)
      box.removeEventListener("keydown", keyed)
      document.removeEventListener("selectionchange", moved)
      box.removeEventListener("keydown", key)
      box.removeEventListener("scroll", edges)
      box.removeEventListener("input", edges)
      document.removeEventListener("visibilitychange", back)
      removeEventListener("pageshow", back)
      removeEventListener("focus", back)
      sized?.disconnect()
      layer.remove()
    }
  }
}
