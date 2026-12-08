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

const device = {
  id: "device",
  label: "On this device",
  available: () => !!window.shellDictation,
  start(opts, emit) {
    const heard = e => {
      const d = e.detail
      if (d.type === "status") return
      emit(d.type === "transcript" ? {type: "transcript", final: d.final, volatile: d.volatile} : d)
      if (d.type === "end") detach()
    }
    const detach = () => removeEventListener("shell:dictation", heard)
    addEventListener("shell:dictation", heard)
    window.shellDictation.start(opts)
    return {
      stop: () => window.shellDictation.stop(),
      cancel: () => window.shellDictation.cancel(),
      detach
    }
  }
}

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

// Words a model may not know, which the person is likely to say here.
const VOCABULARY = ["Loopyard", "Claude", "Codex", "LiveView", "Phoenix", "Elixir", "Hyperkit", "Tailwind", "SwiftUI", "Xcode", "TestFlight", "GitHub", "Docker", "repo", "PR"]

// Wires the microphone button to the message box. The words go in where the
// cursor was, the settled ones kept and the guess after them replaced as it
// improves; typing takes the box back. Returns what the box needs to know:
// `end()`, before it sends, and `destroy()`.
export const dictate = ({box, mic, dropbox, said, changed}) => {
  const using = engine()
  if (!mic || !using) return {end() {}, destroy() {}}
  mic.hidden = false
  mic.title = mic.dataset.labelStart

  let session = null, before = "", after = "", gap = "", quietTimer = null

  const show = state => {
    mic.dataset.state = state
    const on = state !== "idle"
    mic.setAttribute("aria-pressed", on ? "true" : "false")
    mic.setAttribute("aria-label", on ? mic.dataset.labelStop : mic.dataset.labelStart)
    mic.title = on ? mic.dataset.labelStop : mic.dataset.labelStart
    // Keeps the row with the button open while listening, keys or none.
    if (on) dropbox?.setAttribute("data-dictating", "")
    else dropbox?.removeAttribute("data-dictating")
    if (!on) mic.style.setProperty("--level", "0")
  }

  const tell = message => {
    if (!said) return
    said.textContent = message
    said.hidden = !message
    clearTimeout(quietTimer)
    if (message) quietTimer = setTimeout(() => { said.hidden = true }, 6000)
  }

  const write = (final, volatile) => {
    const words = (final + volatile).replace(/^\s+/, "")
    const tail = words && after && !/^[\s.,;:!?)]/.test(after) ? " " : ""
    box.value = before + (words ? gap + words + tail : "") + after
    const at = (before + (words ? gap + words : "")).length
    box.setSelectionRange(at, at)
    changed()
  }

  const finish = () => {
    session?.detach()
    session = null
    show("idle")
  }

  const start = () => {
    tell("")
    const value = box.value
    const from = box.selectionStart ?? value.length, to = box.selectionEnd ?? value.length
    before = value.slice(0, from)
    after = value.slice(to)
    gap = before && !/\s$/.test(before) ? " " : ""
    show("preparing")
    session = using.start({vocabulary: VOCABULARY}, e => {
      if (!session) return
      if (e.type === "state") show(e.state === "idle" ? "idle" : e.state)
      else if (e.type === "transcript") write(e.final || "", e.volatile || "")
      else if (e.type === "level") mic.style.setProperty("--level", String(e.level))
      else if (e.type === "error") tell(e.message || "Dictation stopped.")
      else if (e.type === "end") {
        // A session that ended on its own keeps what it settled on.
        if (e.reason !== "cancelled" && e.text != null) write(e.text, "")
        finish()
      }
    })
  }

  // Ends now, for a send: the box keeps what it shows, and nothing the
  // engine says after this is written.
  const end = () => {
    if (!session) return
    const s = session
    finish()
    s.cancel()
  }

  const press = () => {
    if (session) { session.stop(); show("stopping") } else start()
  }
  mic.addEventListener("click", press)
  // Typing takes the box back: what was heard stays.
  const typed = () => { if (session) { const s = session; finish(); s.stop() } }
  box.addEventListener("input", typed)
  const key = e => { if (e.key === "Escape" && session) { e.preventDefault(); press() } }
  box.addEventListener("keydown", key)

  return {
    end,
    destroy() {
      end()
      clearTimeout(quietTimer)
      mic.removeEventListener("click", press)
      box.removeEventListener("input", typed)
      box.removeEventListener("keydown", key)
    }
  }
}
