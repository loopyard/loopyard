// A file on its way up over a slow link that drops, in WebKit: how far it
// has come is said on its card and on its tile, it goes on from where it was,
// and it arrives whole, once.
// NODE_PATH=/path/to/node_modules mix test --only harness_browser test/loopyard_web/upload_resume_browser_test.exs
import {createRequire} from "node:module"
import assert from "node:assert/strict"
import net from "node:net"
import {join} from "node:path"
import {mkdtempSync, rmSync} from "node:fs"
import {tmpdir} from "node:os"

const {webkit} = createRequire(import.meta.url)("playwright-core")
const [port, id] = process.argv.slice(2)
assert(port && port !== "4040" && process.env.VIEWER)
const SIZE = 3_000_000, PACE = 400_000

let cut = false, sent = 0
const open = new Set()
const proxy = net.createServer(c => {
  if (cut) return c.destroy()
  const s = net.connect(+port, "127.0.0.1")
  open.add(c).add(s)
  let free = Date.now()
  c.on("data", d => {
    sent += d.length
    free = Math.max(free, Date.now()) + d.length / PACE * 1000
    c.pause()
    setTimeout(() => { s.writable && s.write(d); c.resume() }, free - Date.now())
  })
  s.on("data", d => c.write(d))
  for (const [a, b] of [[c, s], [s, c]]) { a.on("error", () => {}); a.on("close", () => { open.delete(a); b.destroy() }) }
})
await new Promise(r => proxy.listen(0, "127.0.0.1", r))
const site = "http://127.0.0.1:" + proxy.address().port
const profile = mkdtempSync(join(tmpdir(), "upload-resume-"))
const errors = []
let page
const shot = name => process.env.HARNESS_SHOTS && page.screenshot({path: join(process.env.HARNESS_SHOTS, name + ".png")})
try {
  const context = await webkit.launchPersistentContext(profile, {hasTouch: true, isMobile: true, colorScheme: "dark", viewport: {width: 390, height: 844}})
  await context.addCookies([{url: site, name: "_loopyard2_" + port, value: process.env.VIEWER}])
  context.setDefaultTimeout(20000)
  page = await context.newPage()
  page.on("pageerror", e => errors.push(e.message))
  await page.goto(site + "/agents/" + id)
  await page.waitForSelector("[data-phx-main].phx-connected", {state: "attached"})
  await page.waitForTimeout(700)
  const before = sent
  await page.evaluate(size => {
    const bytes = new Uint8Array(size)
    for (let i = 0; i < size; i++) bytes[i] = (i * 31 + (i >> 8)) & 255
    document.getElementById("composer").dispatchEvent(new CustomEvent("loopyard:files", {detail: [new File([bytes], "ScreenRecording_12-30-2026 21-19-29_1.mov", {type: "video/quicktime"})]}))
  }, SIZE)
  const tile = page.locator("#composer [data-up]"), card = page.locator("#outgoing [data-send-state]")
  await tile.getByText(/\d+% of 3\.0 MB/).waitFor()
  await shot("upload-tile")
  await page.locator("#composer textarea").fill("here is the recording")
  await page.locator('#composer button[aria-label="Send"]').click()
  await card.getByText(/Sending, [1-9]\d?% of 3\.0 MB/).waitFor()
  await page.waitForTimeout(1500)
  await shot("upload-card")
  const percent = async () => +(await card.first().textContent()).match(/(\d+)%/)?.[1]
  const at = await percent()
  assert(at > 10, "it moves: " + at)

  // Every connection drops, and comes back.
  cut = true
  for (const s of open) s.destroy()
  await page.waitForFunction(() => !window.liveSocket.isConnected())
  await page.waitForTimeout(1500)
  await shot("upload-cut")
  cut = false
  await page.evaluate(() => window.liveSocket.connect())
  await card.getByText(/Sending, \d+% of/).waitFor()
  await page.waitForTimeout(600)
  assert(await percent() >= at - 5, `goes on from where it was: ${at}, then ${await percent()}`)
  await page.locator("#items [data-turn-stamp]", {hasText: "here is the recording"}).waitFor()
  assert(sent - before < SIZE * 1.35, `sent once, not again: ${sent - before}`)
  await page.waitForTimeout(500)
  assert.equal(await page.locator("#composer [data-upload-entry]:visible").count(), 0)

  // The app's Attach sheet: it says how far too, and the file waits in the box.
  await page.goto(site + "/agents/" + id + "/attach")
  await page.waitForSelector("[data-phx-main].phx-connected", {state: "attached"})
  await page.locator("#attach-form input[type=file]").first().setInputFiles({name: "notes.bin", mimeType: "application/octet-stream", buffer: Buffer.alloc(900_000, 7)})
  await page.locator("[data-up]").getByText(/\d+% of 900 KB/).waitFor()
  await shot("upload-sheet")
  await page.waitForURL(site + "/agents/" + id)
  await page.locator('#composer [id^="attached-"]').getByText("notes.bin").waitFor()
  assert.deepEqual(errors, [])
  console.log("upload: ok", at, sent - before)
} catch (e) { await shot("upload-failed"); throw e } finally { rmSync(profile, {recursive: true, force: true}); proxy.close() }
process.exit(0)
