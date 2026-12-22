// A machine's Screen page (LoopyardWeb.ScreenLive): noVNC (vendored
// unmodified in assets/vendor/novnc) drawing that machine's screen, its
// bytes over a WebSocket of their own (LoopyardWeb.ScreenSocket). Loaded
// only by that page's hook (app.js), as a module of its own: noVNC uses
// top-level await, which the app's own bundle cannot carry.
//
// The socket's text frames are Loopyard's ({"opened"}, {"refused"},
// {"ended"}) and stay here; noVNC sees only the binary frames, which are
// the screen sharing protocol's bytes. So the machine's own login (a user
// name and password on a Mac) is typed into noVNC's credentials flow and
// goes only inside that protocol: never to LiveView, never as anything
// the server reads.
import RFB from "../vendor/novnc/core/rfb.js"

// What noVNC takes as a WebSocket: the real one, less Loopyard's text
// frames, which it handles itself (`said`).
class Carrier {
  constructor(url, said) {
    this.binaryType = "arraybuffer"
    this.protocol = ""
    this.onopen = null
    this.onmessage = null
    this.onclose = null
    this.onerror = null
    this._ws = new WebSocket(url)
    this._ws.binaryType = "arraybuffer"
    this._ws.onopen = (e) => this.onopen && this.onopen(e)
    this._ws.onclose = (e) => this.onclose && this.onclose(e)
    this._ws.onerror = (e) => this.onerror && this.onerror(e)
    this._ws.onmessage = (e) => {
      if (typeof e.data === "string") {
        let m = {}
        try { m = JSON.parse(e.data) } catch (_e) {}
        said(m)
      } else if (this.onmessage) {
        this.onmessage(e)
      }
    }
  }

  get readyState() { return this._ws.readyState }
  send(data) { this._ws.send(data) }
  close() { this._ws.close() }
}

export function mount(el) {
  const screen = el.querySelector("[data-screen]")
  const status = el.querySelector("[data-status]")
  const said = el.querySelector("[data-said]")
  const again = el.querySelector("[data-again]")
  const login = el.querySelector("[data-login]")
  const user = el.querySelector("[data-user]")
  const password = el.querySelector("[data-password]")
  const loginNote = el.querySelector("[data-login-note]")
  const typing = el.querySelector("[data-typing]")
  const keyboard = el.querySelector("[data-keyboard]")
  const machine = el.dataset.machine
  const name = el.dataset.name || "This machine"

  let rfb = null
  let over = false
  let wanted = []

  // Shown by style, not `hidden`: a class that sets display outranks it.
  const say = (text, offer) => {
    said.textContent = text || ""
    status.style.display = text ? "" : "none"
    again.style.display = offer ? "" : "none"
  }

  const asking = (on, types) => {
    login.style.display = on ? "" : "none"
    if (!on) {
      user.value = ""
      password.value = ""
      return
    }
    wanted = types || ["password"]
    user.parentElement.style.display = wanted.includes("username") ? "" : "none"
    ;(wanted.includes("username") ? user : password).focus()
  }

  const end = (text) => {
    over = true
    asking(false)
    const was = rfb
    rfb = null
    if (was) { try { was.disconnect() } catch (_e) {} }
    say(text, true)
  }

  const url = () => {
    const token = document.querySelector("meta[name='csrf-token']")?.getAttribute("content")
    const path = location.protocol === "https:" ? "/screen/secure/websocket" : "/screen/websocket"
    const scheme = location.protocol === "https:" ? "wss:" : "ws:"
    const query = new URLSearchParams({machine, _csrf_token: token || ""})
    return `${scheme}//${location.host}${path}?${query}`
  }

  const open = () => {
    over = false
    screen.replaceChildren()
    say(`Opening ${name}'s screen…`, false)

    const carrier = new Carrier(url(), (m) => {
      if (m.opened) say(`Waiting for ${name}…`, false)
      else if (m.refused) end(m.refused)
      else if (m.ended) end(m.ended)
    })

    const mine = new RFB(screen, carrier, {shared: true})
    rfb = mine
    mine.scaleViewport = true
    mine.resizeSession = false
    mine.background = "transparent"

    mine.addEventListener("credentialsrequired", (e) => {
      if (mine !== rfb) return
      say(null)
      asking(true, e.detail && e.detail.types)
    })
    mine.addEventListener("connect", () => {
      if (mine !== rfb) return
      asking(false)
      say(null)
      mine.focus()
    })
    mine.addEventListener("securityfailure", (e) => {
      if (mine !== rfb) return
      const why = e.detail && e.detail.reason
      end(`${name} did not accept that${why ? `: ${why}` : "."}`)
    })
    mine.addEventListener("disconnect", (e) => {
      if (mine !== rfb || over) return
      end(e.detail && e.detail.clean ? "The screen was closed." : `The link to ${name} dropped.`)
    })
  }

  // The machine's own login, handed to noVNC and nowhere else: this form
  // has no LiveView binding and no names, and is never submitted.
  login.addEventListener("submit", (e) => {
    e.preventDefault()
    if (!rfb) return
    const creds = {password: password.value}
    if (wanted.includes("username")) creds.username = user.value
    asking(false)
    say(`Signing in to ${name}…`, false)
    rfb.sendCredentials(creds)
  })

  again.addEventListener("click", () => {
    if (rfb) { try { rfb.disconnect() } catch (_e) {} }
    rfb = null
    open()
  })

  // A phone's keyboard: a field off the screen takes the typing, and each
  // letter goes to the machine as its key.
  keyboard?.addEventListener("click", () => { typing.value = ""; typing.focus() })
  typing?.addEventListener("input", (e) => {
    if (!rfb) return
    const text = e.data || ""
    for (const ch of text) {
      const cp = ch.codePointAt(0)
      rfb.sendKey(cp < 0x100 ? cp : 0x01000000 + cp)
    }
    typing.value = ""
  })
  typing?.addEventListener("keydown", (e) => {
    if (!rfb) return
    const special = {Backspace: 0xff08, Enter: 0xff0d, Tab: 0xff09, Escape: 0xff1b}
    if (special[e.key]) {
      e.preventDefault()
      rfb.sendKey(special[e.key], e.code)
    }
  })

  open()

  return {
    destroy() {
      over = true
      if (rfb) { try { rfb.disconnect() } catch (_e) {} }
      rfb = null
    },
  }
}

// Said once noVNC has finished loading: a module's load event comes
// before its top-level await is done, so the hook waits for this instead.
window.LoopyardScreen = {mount}
window.dispatchEvent(new Event("loopyard:screen"))
