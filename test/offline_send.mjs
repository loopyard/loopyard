// Send with no connection, in WebKit: the words wait in the conversation, the
// box is free, one can be taken back, a reload keeps them, and each goes
// once, in order, when the link is back. The link is a proxy cut here.
// NODE_PATH=/path/to/node_modules mix test --only harness_browser test/loopyard_web/offline_send_browser_test.exs
// Set HARNESS_SHOTS to an existing scratch directory for pictures.
import {createRequire} from "node:module"
import assert from "node:assert/strict"
import net from "node:net"
import {join} from "node:path"
import {mkdtempSync, rmSync} from "node:fs"
import {tmpdir} from "node:os"

const {webkit} = createRequire(import.meta.url)("playwright-core")
const [port, id, only] = process.argv.slice(2)
assert(port && port !== "4040" && process.env.VIEWER)

// up; cut (every connection ended, none opened); mute (taken, never answered).
let link = "up"
const open = new Set()
const proxy = net.createServer(c => {
  if (link === "cut") return c.destroy()
  const s = net.connect(+port, "127.0.0.1")
  open.add(c).add(s)
  c.on("data", d => link !== "mute" && s.write(d)); s.on("data", d => link !== "mute" && c.write(d))
  for (const [a, b] of [[c, s], [s, c]]) { a.on("error", () => {}); a.on("close", () => { open.delete(a); b.destroy() }) }
})
await new Promise(r => proxy.listen(0, "127.0.0.1", r))
const cut = () => { link = "cut"; for (const s of open) s.destroy() }
const site = "http://127.0.0.1:" + proxy.address().port
const png = "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAFklEQVR4nGNgYGD4z8DAwMDAwMAAAAQEAQHmVwKLAAAAAElFTkSuQmCC"
const errors = [], profiles = []
let page, tag
const shot = async name => { if (process.env.HARNESS_SHOTS) await page.screenshot({path: join(process.env.HARNESS_SHOTS, name + "-" + tag + ".png")}) }

try {
  for (const [touch, width] of [[true, 390], [false, 1280]]) {
    tag = touch ? "phone" : "desk"
    if (only && only !== tag) continue
    link = "up"
    const profile = mkdtempSync(join(tmpdir(), "offline-send-"))
    profiles.push(profile)
    const context = await webkit.launchPersistentContext(profile, {hasTouch: touch, isMobile: touch, viewport: {width, height: 844}})
    await context.addCookies([{url: site, name: "_loopyard2_" + port, value: process.env.VIEWER}])
    context.setDefaultTimeout(8000)
    page = await context.newPage()
    page.on("pageerror", e => errors.push(e.message))
    const box = page.locator("#composer textarea")
    const visit = async () => {
      await page.goto(site + "/agents/" + id)
      await page.waitForSelector("[data-phx-main].phx-connected", {state: "attached"})
      await page.waitForTimeout(700)
    }
    const send = async words => { await box.fill(words); await page.locator('#composer button[aria-label="Send"]').click() }
    const card = words => page.locator("#outgoing [data-turn-card]", {hasText: words})
    const gone = () => page.waitForFunction(() => !window.liveSocket.isConnected())
    const back = async () => { link = "up"; await page.evaluate(() => { window.liveSocket.connect() }) }
    // Mine, as the transcript has them, oldest first.
    const mine = () => page.locator("#items [data-turn-stamp]").allTextContents().then(all => all.filter(t => t.includes(tag)).map(t => t.trim()))
    const arrived = words => page.locator("#items [data-turn-stamp]", {hasText: words}).waitFor()

    // 1. Offline: two sent, one of them taken back over a draft begun since.
    console.log("step: 1 " + tag)
    await visit()
    await send("zero " + tag); await arrived("zero " + tag)
    cut(); await gone()
    await send("one " + tag)
    assert.equal(await box.inputValue(), "", "the box is free at once")
    await card("one " + tag).getByText("Offline. Sends when you're back").waitFor()
    await send("two " + tag)
    await box.fill("still typing")
    await page.locator("[data-offline]").waitFor()
    await shot("offline")
    await card("two " + tag).getByRole("button", {name: "Edit"}).click()
    assert.equal(await box.inputValue(), "two " + tag + "\n\nstill typing")
    assert.equal(await card("two " + tag).count(), 0)
    await send("two again " + tag)
    await box.fill("a draft " + tag)
    await back()
    await arrived("two again " + tag)
    await page.waitForTimeout(500)
    assert.equal(await box.inputValue(), "a draft " + tag, "what is being typed stays")
    assert.equal(await page.locator("#outgoing [data-turn-card]").count(), 0)
    assert(await page.locator("[data-offline]").isHidden())
    const order = (await mine()).map(t => ["zero", "one", "two again"].find(w => t.includes(w + " " + tag)))
    assert.deepEqual(order, ["zero", "one", "two again"])

    // 2. A picture goes with its own message, not the one before or after.
    console.log("step: 2 " + tag)
    cut(); await gone()
    await send("plain " + tag)
    await page.evaluate(png => {
      const bytes = Uint8Array.from(atob(png), c => c.charCodeAt(0))
      document.getElementById("composer").dispatchEvent(new CustomEvent("loopyard:files", {detail: [new File([bytes], "shot.png", {type: "image/png"})]}))
    }, png)
    await page.waitForTimeout(300)
    await send("pictured " + tag)
    await card("pictured " + tag).getByText("1 attachment").waitFor()
    await send("after " + tag)
    await shot("pictures")

    // 3. The page is loaded again before any has gone, on a link so slow it
    // is not joined yet: they are there, and one sent then goes too.
    console.log("step: 3 " + tag)
    link = "up"
    await page.addInitScript(() => {
      const Real = window.WebSocket
      window.WebSocket = class extends Real { constructor(url, p) { super(url.replace("/live/", window.name === "slow" ? "/none/" : "/live/"), p) } }
    })
    await page.evaluate(() => { window.name = "slow" })
    await page.route("**/live/longpoll**", r => r.abort())
    await page.goto(site + "/agents/" + id)
    await card("after " + tag).waitFor()
    assert.equal(await page.locator("#outgoing [data-turn-card]").count(), 3)
    await send("early " + tag)
    await card("early " + tag).waitFor()
    await box.fill("typed early " + tag)
    await page.waitForTimeout(300)
    await shot("early")
    await page.unroute("**/live/longpoll**")
    await page.evaluate(() => { window.name = ""; window.liveSocket.disconnect(() => window.liveSocket.connect()) })
    await arrived("early " + tag)
    await page.waitForTimeout(500)
    assert.equal(await box.inputValue(), "typed early " + tag)
    const last = (await mine()).slice(3).map(t => ["plain", "pictured", "after", "early"].find(w => t.includes(w + " " + tag)))
    assert.deepEqual(last, ["plain", "pictured", "after", "early"])
    for (const [w, n] of [["plain", 0], ["pictured", 1], ["after", 0]])
      assert.equal(await page.locator("#items [data-turn-stamp]", {hasText: w + " " + tag}).locator("img").count() > 0 ? 1 : 0, n, w)

    // 4. The link dies without a word as one goes: the next waits behind it,
    // and each arrives once.
    console.log("step: 4 " + tag)
    link = "mute"
    await send("lost " + tag)
    await send("behind " + tag)
    await card("behind " + tag).getByText("Sends next").waitFor()
    cut(); await gone()
    await card("lost " + tag).getByText("Waiting for connection").waitFor()
    await shot("behind")
    assert(await card("lost " + tag).getByRole("button", {name: "Edit"}).isHidden(), "one that may have arrived is not taken back")
    await back()
    await arrived("behind " + tag)
    await page.waitForTimeout(500)
    for (const w of ["lost", "behind"]) assert.equal((await mine()).filter(t => t.includes(w + " " + tag)).length, 1, w)
    assert.deepEqual(await page.evaluate(() => Object.keys(localStorage).filter(k => /^(outbox|sending|files):/.test(k))), [])
    await context.close()
  }
  assert.deepEqual(errors, [])
  console.log("offline send: ok")
} catch (e) { await shot("failed").catch(() => {}); throw e } finally {
  for (const p of profiles) rmSync(p, {recursive: true, force: true})
  proxy.close()
}
process.exit(0)
