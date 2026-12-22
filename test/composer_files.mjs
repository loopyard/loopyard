// Files a message cannot take: one the device can no longer read, and one
// whose upload stops. Run with Playwright WebKit, after mix assets.build:
// NODE_PATH=/path/to/node_modules mix test --only harness_browser test/loopyard_web/composer_files_browser_test.exs
// Set HARNESS_SHOTS to an existing scratch directory for pictures.
import {createRequire} from "node:module"
import assert from "node:assert/strict"
import {join} from "node:path"
import {mkdtempSync, rmSync} from "node:fs"
import {tmpdir} from "node:os"

const {webkit} = createRequire(import.meta.url)("playwright-core")
const [port, id] = process.argv.slice(2)
assert(port && port !== "4040" && process.env.VIEWER)
const site = "http://127.0.0.1:" + port
const url = site + "/agents/" + id

// WebKit can give back a File whose bytes are gone (an app updated or
// restarted under it): every read of it fails. Files named gone* act so
// here, and so does every slice and copy of one. A file named stall* reads
// whole, but LiveView's chunked reads of it never answer (an upload that
// stops), until `window.unstall`.
const brokenFiles = () => {
  const gone = new WeakSet(), stall = new WeakSet()
  const isGone = b => gone.has(b) || /^gone/.test(b?.name || "")
  const isStall = b => !window.unstall && (stall.has(b) || /^stall/.test(b?.name || ""))
  const slice = Blob.prototype.slice
  Blob.prototype.slice = function (...a) {
    const s = slice.apply(this, a)
    if (isGone(this)) gone.add(s)
    if (stall.has(this) || /^stall/.test(this.name || "")) stall.add(s)
    return s
  }
  const whole = Blob.prototype.arrayBuffer
  Blob.prototype.arrayBuffer = function () {
    return isGone(this) ? Promise.reject(new DOMException("gone", "NotReadableError")) : whole.call(this)
  }
  const read = FileReader.prototype.readAsArrayBuffer
  FileReader.prototype.readAsArrayBuffer = function (b) {
    if (isGone(b)) { setTimeout(() => this.dispatchEvent(new ProgressEvent("error"))); return }
    if (isStall(b)) return
    return read.call(this, b)
  }
  // A copy of a file is as broken as the file. Still a File, which the
  // tray (IndexedDB) can keep.
  window.File = new Proxy(File, {
    construct(F, [parts, ...rest]) {
      const f = new F(parts, ...rest)
      if (parts.some(p => p instanceof Blob && isGone(p))) gone.add(f)
      if (parts.some(p => p instanceof Blob && stall.has(p))) stall.add(f)
      return f
    }
  })
}

// A real picture, so a good tile draws as one.
const png = "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAFklEQVR4nGNgYGD4z8DAwMDAwMAAAAQEAQHmVwKLAAAAAElFTkSuQmCC"

// page.evaluate has no timeout of its own: a stuck one fails, named.
const within = (promise, what, ms = 15000) => Promise.race([promise,
  new Promise((_, no) => setTimeout(() => no(new Error("timed out: " + what)), ms))])
const step = what => console.log("step: " + what)

const errors = []
const profiles = []
const shot = async (page, name) => {
  if (process.env.HARNESS_SHOTS)
    await page.screenshot({path: join(process.env.HARNESS_SHOTS, name + ".png")})
}

try {
  for (const [touch, width] of [[false, 1280], [true, 390]]) {
    // A profile on disk: WebKit keeps no files in IndexedDB (the tray) in
    // a private context.
    const profile = mkdtempSync(join(tmpdir(), "composer-files-"))
    profiles.push(profile)
    const context = await webkit.launchPersistentContext(profile,
      {hasTouch: touch, isMobile: touch, viewport: {width, height: 844}})
    await context.addCookies([{url: site, name: "_loopyard2_" + port, value: process.env.VIEWER}])
    await context.addInitScript(brokenFiles)
    context.setDefaultTimeout(15000)
    const tag = touch ? "phone" : "desk"
    const page = await context.newPage()
    page.on("pageerror", e => errors.push(e.message))
    const open = async () => {
      await page.goto(url)
      await page.waitForSelector("[data-phx-main].phx-connected", {state: "attached"})
      // The box has asked the tray and given the server what it holds.
      await page.waitForTimeout(600)
    }
    const give = names => page.evaluate(([names, png]) => {
      const bytes = Uint8Array.from(atob(png), c => c.charCodeAt(0))
      const files = names.map(n => new File([n.startsWith("gone") ? new Uint8Array(400).fill(7) : bytes], n, {type: "image/png"}))
      document.getElementById("composer").dispatchEvent(new CustomEvent("loopyard:files", {detail: files}))
    }, [names, png])
    const tray = () => within(page.evaluate(agent => new Promise(ok => {
      const r = indexedDB.open("loopyard-tray", 1)
      r.onupgradeneeded = () => r.result.createObjectStore("files")
      r.onsuccess = () => {
        const g = r.result.transaction("files").objectStore("files").get(agent)
        g.onsuccess = () => ok((g.result || []).map(f => f.name))
      }
    }), id), "reading the tray")
    const send = async text => {
      await page.locator("#composer textarea").fill(text)
      await page.locator('#composer button[aria-label="Send"]').click()
    }
    const delivered = text => page.locator("#items [data-turn-stamp]", {hasText: text}).waitFor()
      .catch(async e => { await shot(page, "failed-" + tag); throw e })
    const pending = () => page.evaluate(agent => localStorage.getItem("sending:" + agent), id)
    const tiles = () => page.locator("#composer [data-upload-entry]:visible").count()
    const note = page.locator("#composer [data-files-note]")

    step("1 " + tag)
    // 1. A picture that cannot be read is left out, said in a line, and the
    // rest of the message goes.
    await open()
    await give(["good-" + tag + ".png", "gone-" + tag + ".png"])
    await page.waitForTimeout(500)
    await send("one " + tag)
    await delivered("one " + tag)
    await note.filter({hasText: "A picture could not be read and was left out"}).waitFor()
    await shot(page, "1-unreadable-" + tag)
    assert.equal(await tiles(), 0)
    assert.deepEqual(await tray(), [])
    assert.equal(await pending(), null)

    // 2. Stuck from before: a tray holding a picture that cannot be read and
    // a message on its way, as a page before this one left them.
    step("2 " + tag)
    await within(page.evaluate(([agent, png, tag]) => new Promise((ok, no) => {
      const bytes = Uint8Array.from(atob(png), c => c.charCodeAt(0))
      const files = [new File([bytes], "good2-" + tag + ".png", {type: "image/png"}),
        new File([new Uint8Array(400)], "gone2-" + tag + ".png", {type: "image/png"})]
      localStorage.setItem("sending:" + agent, JSON.stringify({stamp: "stuck-" + tag, text: "two " + tag, command: ""}))
      const r = indexedDB.open("loopyard-tray", 1)
      r.onsuccess = () => {
        const t = r.result.transaction("files", "readwrite")
        t.objectStore("files").put(files, agent)
        t.oncomplete = ok
        t.onerror = t.onabort = () => no(t.error)
      }
    }), [id, png, tag]), "filling the tray")
    await open()
    await delivered("two " + tag)
    await shot(page, "2-stuck-before-" + tag)
    assert.equal(await tiles(), 0)
    assert.deepEqual(await tray(), [])
    assert.equal(await pending(), null)

    step("3 " + tag)
    // 3. An upload that stops: the card says so, the message is kept, and
    // it goes without the picture when asked.
    await give(["stall-" + tag + ".png"])
    await page.waitForTimeout(300)
    await send("three " + tag)
    const card = page.locator("#outgoing [data-turn-card]", {hasText: "three " + tag})
    await card.getByText("Couldn't send the picture").waitFor()
    await shot(page, "3-stalled-" + tag)
    assert.notEqual(await pending(), null)
    await card.getByRole("button", {name: "Send without it"}).click()
    await delivered("three " + tag)
    assert.equal(await tiles(), 0)
    assert.deepEqual(await tray(), [])
    assert.equal(await pending(), null)

    step("3b " + tag)
    // 3b. Try again: the picture goes up this time, and with the message.
    await give(["stall2-" + tag + ".png"])
    await page.waitForTimeout(300)
    await send("four " + tag)
    const again = page.locator("#outgoing [data-turn-card]", {hasText: "four " + tag})
    await again.getByText("Couldn't send the picture").waitFor()
    await page.evaluate(() => { window.unstall = true })
    await again.getByRole("button", {name: "Try again"}).click()
    await delivered("four " + tag)
    await page.locator("#items [data-turn-stamp]", {hasText: "four " + tag}).locator("img").first().waitFor()
    assert.equal(await tiles(), 0)
    assert.deepEqual(await tray(), [])
    await page.evaluate(() => { window.unstall = false })

    step("4 " + tag)
    // 4. The ✕ on a tile that never comes up takes it from the tray and
    // from the message waiting for it, which then goes.
    await give(["stall3-" + tag + ".png"])
    await page.waitForTimeout(300)
    await send("five " + tag)
    await page.locator("#composer [data-upload-entry] button[data-drop-ref]").click()
    await delivered("five " + tag)
    assert.equal(await tiles(), 0)
    assert.deepEqual(await tray(), [])
    assert.equal(await pending(), null)

    await context.close()
  }
  assert.deepEqual(errors, [])
} finally {
  for (const profile of profiles) rmSync(profile, {recursive: true, force: true})
}
