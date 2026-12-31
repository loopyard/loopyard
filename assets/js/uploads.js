// Files on their way up. LiveView's own way sends 64 KB, waits for the
// answer, and starts from nothing when the page's connection drops: on a
// plane's wifi a screen recording never got there (Brad, 2026-12-30). Here a
// file goes over requests of its own, in pieces as large as the link takes,
// and goes on from what the server has (`Loopyard.Arriving`), through a
// dropped link, a page joined again and a page loaded again.
//
// How far each has come is drawn here too, on every `[data-up]` that names it.

const going = new Map()
const sleep = ms => new Promise(r => setTimeout(r, ms))
const token = () => document.querySelector("meta[name='csrf-token']")?.getAttribute("content")

// Not a secret: enough to tell two files of one name, size and time apart.
const fingerprint = async file => {
  let h = 2166136261
  const step = 32768
  for (const at of [0, Math.max(0, (file.size >> 1) - step / 2), Math.max(0, file.size - step)])
    for (const b of new Uint8Array(await file.slice(at, at + step).arrayBuffer())) h = Math.imul(h ^ b, 16777619)
  return file.size + "-" + (h >>> 0).toString(16)
}

const ask = (method, url, print, body, moved) => new Promise(ok => {
  const x = new XMLHttpRequest()
  let last = Date.now()
  // Nothing moving for this long: given up on, and gone on from there.
  const watch = setInterval(() => { if (Date.now() - last > 25000) x.abort() }, 1000)
  x.open(method, url)
  x.setRequestHeader("x-file-print", print)
  x.setRequestHeader("x-csrf-token", token())
  if (body) x.setRequestHeader("content-type", "application/octet-stream")
  x.upload.onprogress = e => { last = Date.now(); moved?.(e.loaded) }
  x.onloadend = () => {
    clearInterval(watch)
    let have = null
    try { have = JSON.parse(x.responseText).have } catch (_) {}
    ok({status: x.status, have: Number.isInteger(have) ? have : null})
  }
  moved?.(0, x)
  x.send(body)
})

const start = (url, file) => {
  const t = {url, file, size: file.size, have: 0, at: 0, movedAt: Date.now(), samples: [], entries: new Set(), stopped: false}
  going.set(url, t)
  const at = n => {
    if (n > t.at) t.movedAt = Date.now()
    t.at = n
    const now = Date.now()
    if (!t.samples.length || now - t.samples.at(-1)[0] > 500) t.samples.push([now, n])
    while (t.samples.length > 40) t.samples.shift()
    for (const e of t.entries) tell(e, t)
  }
  const run = async () => {
    const print = await fingerprint(file)
    let piece = 256 * 1024, bad = 0, known = false
    while (!t.stopped) {
      if (known && t.have >= t.size) return true
      const began = Date.now(), from = t.have
      const {status, have} = known
        ? await ask("PUT", url + "?at=" + from, print, file.slice(from, from + piece), (n, x) => {
            if (x) t.request = x
            else at(from + Math.min(n, piece, t.size - from))
          })
        : await ask("GET", url, print)
      if (have !== null) { known = true; t.have = have; at(have) }
      if (status === 200) {
        bad = 0
        const took = Date.now() - began
        if (from < have) piece = took < 2000 ? Math.min(piece * 2, 4 << 20) : took > 8000 ? Math.max(piece >> 1, 64 << 10) : piece
        continue
      }
      if (status === 409 && have !== null) continue
      // Refused, not lost: this file is not going to go.
      if (status === 413 || status === 404 || status === 403) return false
      known = false
      piece = Math.max(piece >> 1, 64 << 10)
      await sleep(Math.min(500 * 2 ** bad++, 8000))
    }
    return null
  }
  run().catch(e => { console.error(e); return false }).then(done => {
    if (going.get(url) === t) going.delete(url)
    for (const e of [...t.entries]) {
      if (done) e.entry.progress(100)
      else if (done === false) e.entry.error("failed")
    }
    draw()
  })
  return t
}

// The page's process hears every so often, not at every byte: each word to
// it is one more on a link that has little room.
const tell = (e, t) => {
  const percent = Math.min(99, Math.floor(t.at / t.size * 100)), now = Date.now()
  if (percent < e.told + 5 && !(percent > e.told && now - e.toldAt > 5000)) return
  e.told = percent
  e.toldAt = now
  try { e.entry.progress(percent) } catch (_) {}
}

export const Uploaders = {
  Resume(entries, onViewError) {
    for (const entry of entries) {
      const url = entry.meta.url
      const e = {entry, told: 0, toldAt: Date.now(), name: entry.fileEl.getAttribute("data-phx-upload-ref") + ":" + entry.ref}
      const t = going.get(url) || start(url, entry.file)
      t.entries.add(e)
      clearTimeout(t.lonely)
      const leave = () => {
        t.entries.delete(e)
        // The page may only have lost its connection: it comes back for it,
        // and meanwhile the file goes on by itself.
        if (!t.entries.size) t.lonely = setTimeout(() => stop(t), 600000)
      }
      entry.onCancel(leave)
      onViewError(leave)
    }
    draw()
  }
}

const stop = t => {
  t.stopped = true
  going.delete(t.url)
  t.request?.abort()
}
// Taken off a message: no more of it is sent.
export const dropUpload = file => { for (const t of going.values()) if (same(t.file, file)) stop(t) }

// Asked again at once, rather than when it would have been.
export const hurry = files => { for (const t of going.values()) if (files.some(f => same(t.file, f))) t.request?.abort() }

const same = (a, b) => a === b || (a.name === b.name && a.size === b.size && a.lastModified === b.lastModified && a.type === b.type)

// Of these files, how far those still on their way have come, or null.
export const howFar = files => {
  const mine = [...going.values()].filter(t => files.some(f => same(t.file, f)))
  if (!mine.length) return null
  const size = files.reduce((n, f) => n + f.size, 0)
  // One not on its way any more is there.
  const at = size - mine.reduce((n, t) => n + t.size - t.at, 0)
  const rate = mine.reduce((n, t) => n + speed(t), 0)
  return {at, size, movedAt: Math.max(...mine.map(t => t.movedAt)), left: rate > 0 ? (size - at) / rate : null}
}

// Bytes a second, over the last while.
const speed = t => {
  const now = Date.now(), old = t.samples.find(([when]) => now - when < 20000)
  return old && now - old[0] > 3000 ? (t.at - old[1]) / ((now - old[0]) / 1000) : 0
}

const megabytes = n => n < 1e6 ? Math.max(1, Math.round(n / 1e3)) + " KB" : (n / 1e6).toFixed(n < 1e7 ? 1 : 0) + " MB"
const time = s => s < 60 ? "under a minute left" : `about ${Math.round(s / 60)} min left`

// "43% of 48 MB, about 2 min left"
export const words = ({at, size, movedAt, left}) => {
  const so = `${Math.min(99, Math.floor(at / size * 100))}% of ${megabytes(size)}`
  if (Date.now() - movedAt > 6000) return so + ", waiting for the connection"
  return left ? `${so}, ${time(left)}` : so
}

const draw = () => {
  const drawn = new Set()
  for (const t of going.values()) for (const e of t.entries) {
    const el = document.querySelector(`[data-up="${CSS.escape(e.name)}"]`)
    if (!el) continue
    const far = howFar([t.file])
    drawn.add(el)
    el.hidden = false
    el.querySelector("[data-up-bar]").style.width = far.at / far.size * 100 + "%"
    const line = el.querySelector("[data-up-words]")
    if (line) line.textContent = line.dataset.upWords === "short" ? Math.floor(Math.min(99, far.at / far.size * 100)) + "%" : words(far)
  }
  for (const el of document.querySelectorAll("[data-up]:not([hidden])")) if (!drawn.has(el)) el.hidden = true
}
setInterval(() => { if (going.size || document.querySelector("[data-up]:not([hidden])")) draw() }, 500)
