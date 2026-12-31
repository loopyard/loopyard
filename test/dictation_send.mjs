// Send pressed while dictation listens (Brad, 2026-12-26: "there's just a
// big delay, and sometimes it sends, sometimes it doesn't"). Run with
// Playwright WebKit, after mix assets.build:
// NODE_PATH=/path/to/node_modules mix test --only harness_browser test/loopyard_web/dictation_send_browser_test.exs
import {createRequire} from "node:module"
import assert from "node:assert/strict"

const {webkit} = createRequire(import.meta.url)("playwright-core")
const [port, id] = process.argv.slice(2)
assert(port && port !== "4040" && process.env.VIEWER)
const site = "http://127.0.0.1:" + port

// The app's engine as the page knows it: the words are the test's to say.
const engine = () => {
  const tell = detail => dispatchEvent(new CustomEvent("shell:dictation", {detail}))
  let state = "idle"
  window.shellDictation = {
    start() { state = "listening"; setTimeout(() => tell({type: "state", state})) },
    stop() { state = "idle"; tell({type: "end", reason: "stopped"}) },
    cancel() { state = "idle"; tell({type: "end", reason: "cancelled"}) },
    claim() {},
    status: async () => ({state})
  }
  let final = ""
  window.say = (words, guess = "") => { final += words; tell({type: "transcript", final, volatile: guess}) }
  // A voice, or a noisy room: loud readings that do not stop.
  window.noise = on => {
    clearInterval(window.noisy)
    if (on) window.noisy = setInterval(() => tell({type: "level", level: 0.3}), 50)
  }
}

const browser = await webkit.launch()
const errors = []
try {
  for (const [tag, width, touch] of [["desk", 1280, false], ["phone", 390, true]]) {
    const context = await browser.newContext({hasTouch: touch, isMobile: touch, viewport: {width, height: 844}})
    await context.addCookies([{url: site, name: "_loopyard2_" + port, value: process.env.VIEWER}])
    await context.addInitScript(engine)
    context.setDefaultTimeout(20000)
    const page = await context.newPage()
    page.on("pageerror", e => errors.push(e.message))
    await page.goto(site + "/agents/" + id)
    await page.waitForSelector("[data-phx-main].phx-connected", {state: "attached"})
    const press = () => page.locator("[data-dropbox] button[type=submit]").first().evaluate(b => b.click())
    // How long after the press the message shows, and whether the words are
    // still seen in the box then.
    const shows = (words, ms) => page.waitForFunction(words =>
      [...document.querySelectorAll("#outgoing [data-turn-card], #conversation [data-turn-card]")]
        .some(c => c.textContent.includes(words)), words, {timeout: ms})
    const saved = words => page.waitForFunction(words =>
      [...document.querySelectorAll("#items [data-turn-card]")].some(c => c.textContent.includes(words)), words)

    // At once, or as soon as the message before it is answered for.
    const empties = what => page.waitForFunction(() => document.querySelector("[data-dropbox] textarea").value === "", null, {timeout: 5000})
      .catch(() => { throw new Error(tag + what) })

    await page.locator("[data-mic]").click()
    await page.waitForSelector("[data-mic][data-state=listening]")

    // 1. In a room that never goes quiet it still goes, and shows at once.
    await page.evaluate(() => window.noise(true))
    await page.evaluate(tag => window.say("", "alpha words " + tag), tag)
    await press()
    await shows("alpha words " + tag, 500).catch(() => { throw new Error(tag + ": nothing showed when Send was pressed") })
    assert(await page.evaluate(() => {
      const t = document.querySelector("[data-dropbox] textarea")
      return !t.value || getComputedStyle(t).color.endsWith(", 0)")
    }), tag + ": the words left the box as they were sent")
    // The last words, heard a moment after the press, go with it.
    await page.waitForTimeout(250)
    await page.evaluate(tag => window.say(`alpha words ${tag} and the last`), tag)
    await saved(`alpha words ${tag} and the last`).catch(() => { throw new Error(tag + ": never sent while there was noise") })
    await empties(": the box is empty once it has gone")

    // 2. Talking straight on: the next words are the next message, and a
    // second press does not wait at all.
    await page.evaluate(tag => window.say(" beta words " + tag), tag)
    await press()
    await press()
    await empties(": a second press sends it")
    await saved("beta words " + tag)

    // 3. Leaving right after Send: it has gone.
    await page.evaluate(tag => window.say(" gamma words " + tag), tag)
    await press()
    await page.evaluate(() => document.body.dispatchEvent(new PointerEvent("pointerdown", {bubbles: true})))
    await empties(": a press elsewhere lets it go first")
    await saved("gamma words " + tag)

    // 4. Pressed while the one before is still on its way: it follows it.
    // The page's own copy of the last send stands in for a slow server.
    await page.evaluate(() => window.noise(false))
    await page.waitForTimeout(1000)
    await page.evaluate(() => {
      const view = window.liveSocket.main
      const real = view.pushWithReply
      const held = []
      view.pushWithReply = function (...a) { return new Promise((yes, no) => held.push(() => real.apply(this, a).then(yes, no))) }
      window.slow = () => { view.pushWithReply = real; held.forEach(go => go()) }
    })
    await page.evaluate(tag => window.say(" delta words " + tag), tag)
    await page.waitForTimeout(600)
    await press()
    await page.waitForTimeout(1200)
    await page.evaluate(tag => window.say(" epsilon words " + tag), tag)
    await page.waitForTimeout(600)
    await press()
    await page.waitForTimeout(1200)
    await page.locator("#outgoing [data-turn-card]", {hasText: "epsilon words " + tag}).getByText("Sends next").waitFor()
      .catch(() => { throw new Error(tag + ": says it goes after the one before") })
    await page.evaluate(() => window.slow())
    await saved("delta words " + tag)
    await saved("epsilon words " + tag).catch(() => { throw new Error(tag + ": a send pressed while one was going was lost") })
    await page.locator("[data-mic]").click()

    // 5. A thumb that slides on Send as it presses: iOS gives the page no
    // click, only the finger lifting. On the button it sends, once; off it,
    // or with a click right behind, nothing is added.
    if (touch) {
      const box = page.locator("[data-dropbox] textarea")
      const lift = (dx, click) => page.locator("[data-dropbox] button[type=submit]").first().evaluate((b, [dx, click]) => {
        const r = b.getBoundingClientRect(), at = {clientX: r.x + r.width / 2, clientY: r.y + r.height / 2}
        const touch = (type, key, x) => b.dispatchEvent(Object.assign(new Event(type, {bubbles: true}), {[key]: [{...at, clientX: at.clientX + x}]}))
        touch("touchstart", "touches", 0)
        touch("touchend", "changedTouches", dx)
        if (click) b.click()
      }, [dx, click])
      await box.fill("slid off")
      await lift(120, false)
      await page.waitForTimeout(300)
      assert.equal(await box.inputValue(), "slid off")
      await box.fill("zeta words " + tag)
      await lift(12, false)
      await empties(": a press that slid on the button sends")
      await saved("zeta words " + tag)
      await box.fill("eta words " + tag)
      await lift(0, true)
      await saved("eta words " + tag)
      await page.waitForTimeout(300)
    }
    await context.close()
  }
  assert.deepEqual(errors, [])
} finally {
  await browser.close()
}
