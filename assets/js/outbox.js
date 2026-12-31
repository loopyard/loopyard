// Messages sent while the page had no connection (or while one before them
// was still going), by agent, oldest first: {stamp, text, command, count of
// files, attached, left}. Kept in localStorage, so a reload, a closed app or
// a dead battery loses none; each goes once, by its stamp. Their files wait
// in the tray under the agent and the stamp (app.js).
//
// Read and written whole each time: two pages can have the same agent open,
// and one must not bring back what the other has sent.
const key = agent => "outbox:" + agent
export const newStamp = () => crypto.randomUUID ? crypto.randomUUID() : String(Date.now()) + Math.random()

const write = (agent, items) => {
  try {
    items.length ? localStorage.setItem(key(agent), JSON.stringify(items)) : localStorage.removeItem(key(agent))
    return true
  } catch (_) { return false }
}

export const outbox = {
  all(agent) {
    try { return JSON.parse(localStorage.getItem(key(agent)) || "[]") } catch (_) { return [] }
  },
  // Added at the end (or the front), or changed where it stands.
  // False when the browser would not keep it.
  put(agent, {stamp, text, command, files, attached, left}, first = false) {
    const item = {stamp, text, command: command || "", files: files?.length || 0, attached: attached || [], left: !!left}
    const items = this.all(agent), at = items.findIndex(i => i.stamp === stamp)
    if (at >= 0) items[at] = item
    else first ? items.unshift(item) : items.push(item)
    return write(agent, items)
  },
  remove(agent, stamp) { write(agent, this.all(agent).filter(i => i.stamp !== stamp)) }
}

// The page is up before its connection is, and on a slow link that is many
// seconds. What is typed then is a draft like any other, and Send then puts
// it in the outbox: the box's own hook (Composer) takes over once the page is
// joined, and sends it. `draw` shows the card.
export const beforeJoined = (draw, changed) => {
  const early = e => {
    const form = e.target.closest?.("#composer")
    return form && !form.joined && form.dataset.agent ? form : null
  }
  const box = document.querySelector("#composer textarea")
  const form = box?.closest("form")
  if (form?.dataset.agent) {
    try { box.value ||= localStorage.getItem("draft:" + form.dataset.agent) || "" } catch (_) {}
    for (const item of outbox.all(form.dataset.agent)) draw(item, "Waiting for connection")
  }
  document.addEventListener("input", e => {
    const form = early(e)
    if (form && e.target.matches("textarea"))
      try { localStorage.setItem("draft:" + form.dataset.agent, e.target.value) } catch (_) {}
  }, true)
  document.addEventListener("keydown", e => {
    if (!early(e) || !e.target.matches("textarea")) return
    if (e.key !== "Enter" || e.shiftKey || e.isComposing || matchMedia("(pointer: coarse)").matches) return
    e.preventDefault()
    early(e).requestSubmit()
  }, true)
  document.addEventListener("submit", e => {
    const form = early(e)
    if (!form) return
    e.preventDefault()
    e.stopImmediatePropagation()
    const box = form.querySelector("textarea"), agent = form.dataset.agent
    if (!box.value.trim()) return
    const item = {stamp: newStamp(), text: box.value}
    if (!outbox.put(agent, item)) return
    draw(item, "Waiting for connection")
    box.value = ""
    try { localStorage.removeItem("draft:" + agent) } catch (_) {}
    changed()
  }, true)
}
