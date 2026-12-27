// Following the end of a conversation, in WebKit, on the agent's page and a
// watch link's (they share the Scroll hook). Run after mix assets.build:
// NODE_PATH=/path/to/node_modules mix test --only harness_browser test/loopyard_web/tail_browser_test.exs
// Output streams in all the while (the ExUnit side sends it).
import {createRequire} from "node:module"
import assert from "node:assert/strict"
import {join} from "node:path"

const {webkit} = createRequire(import.meta.url)("playwright-core")
const [port, agentPath, watchPath] = process.argv.slice(2)
assert(port && port !== "4040" && process.env.VIEWER)
const site = "http://127.0.0.1:" + port
const browser = await webkit.launch()
const errors = []

const read = page => page.evaluate(() => {
  const el = document.getElementById("conversation")
  return {
    top: el.scrollTop,
    below: el.scrollHeight - el.scrollTop - el.clientHeight,
    height: el.scrollHeight,
    away: el.hasAttribute("data-away"),
    // The arrow over the end, or the message box's own while it is empty.
    arrow: [...document.querySelectorAll("[data-bottom]")]
      .some(a => getComputedStyle(a).display !== "none" && a.getBoundingClientRect().width > 0)
  }
})

// The item the reader is looking at, and where on the screen it is.
const looking = page => page.evaluate(() => {
  const el = document.getElementById("conversation")
  const box = el.getBoundingClientRect()
  const item = [...document.querySelectorAll("#items > [data-kind]")]
    .find(i => i.getBoundingClientRect().bottom > box.top + box.height / 2)
  return {id: item.id, y: item.getBoundingClientRect().top}
})

// Following: the end is reached again within a frame or two of each
// arrival (a loaded machine draws frames late), and never let go.
const follows = async (page, what) => {
  await page.waitForFunction(() => {
    const el = document.getElementById("conversation")
    return el.scrollHeight - el.scrollTop - el.clientHeight < 2
  }, null, {timeout: 3000}).catch(() => {})
  const now = await read(page)
  assert(now.below < 2 && !now.away, `${what} (${JSON.stringify(now)})`)
}

// More output arrived (the page may hold no more items than before: at its
// window, the oldest leaves as each new one comes).
const newest = page => page.evaluate(() => [...document.querySelectorAll("#items > [data-kind]")].pop()?.id)
const grown = async (page, what = "") => {
  const was = await newest(page)
  await page.waitForFunction(was => [...document.querySelectorAll("#items > [data-kind]")].pop()?.id !== was, was)
    .catch(e => { throw new Error(`no new output ${what}: ${page.url()} ${was}`) })
}

// A small move up, the way each hand makes it.
const nudge = {
  wheel: async page => {
    const box = await page.locator("#conversation").boundingBox()
    await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2)
    await page.mouse.wheel(0, -40)
  },
  // WebKit here has no touch scrolling to drive: the finger's events, then
  // the scroll they make.
  // WebKit here neither scrolls by touch nor makes a Touch: the finger's
  // events as the hook reads them, then the scroll they make.
  touch: page => page.evaluate(() => {
    const el = document.getElementById("conversation")
    const touch = (type, y) => {
      const e = new Event(type, {bubbles: true})
      const at = [{identifier: 1, target: el, clientX: 100, clientY: y ?? 430, pageX: 100, pageY: y ?? 430}]
      Object.defineProperty(e, "touches", {value: y == null ? [] : at})
      Object.defineProperty(e, "changedTouches", {value: at})
      el.dispatchEvent(e)
    }
    touch("touchstart", 400)
    touch("touchmove", 430)
    el.scrollTop -= 30
    touch("touchend")
  }),
  // The top asked for in the app, as Hyperkit does it: told, then a glide.
  top: page => page.evaluate(() => {
    const el = document.getElementById("conversation")
    el.dispatchEvent(new CustomEvent("shell:top", {bubbles: true, cancelable: true}))
    el.scrollBy({top: -60, behavior: "smooth"})
  }),
  // A scrollbar dragged: no event but the scroll itself.
  bar: page => page.evaluate(() => { document.getElementById("conversation").scrollTop -= 6 }),
  key: async page => {
    // Over the conversation, pressing nothing in it (a press near its top
    // would load the piece before).
    const box = await page.locator("#conversation").boundingBox()
    await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2)
    await page.keyboard.press("ArrowUp")
  }
}

try {
  for (const [width, touch, hands] of [[1280, false, ["wheel", "bar", "key"]], [390, true, ["touch", "bar", "top"]]]) {
    const context = await browser.newContext({
      hasTouch: touch, isMobile: touch, viewport: {width, height: 844}
    })
    await context.addCookies([{url: site, name: "_loopyard2_" + port, value: process.env.VIEWER}])
    context.setDefaultTimeout(20000)

    for (const path of [agentPath, watchPath]) {
      const page = await context.newPage()
      page.on("pageerror", e => errors.push(e.message))
      await page.goto(site + path)
      await page.waitForSelector("[data-phx-main].phx-connected", {state: "attached"})
      const what = `${path.split("/")[1]} at ${width}`

      for (const hand of hands) {
        // Following: it opens on the end and stays there as output comes.
        await grown(page)
        await follows(page, `${what}: follows the end before ${hand}`)

        // A few pixels up lets go at once, and what is read holds still
        // while more comes in below and the oldest leaves above.
        await nudge[hand](page)
        await page.waitForTimeout(200)
        const held = await looking(page)
        await grown(page, `${what} after ${hand}`)
        await grown(page, `${what} after ${hand}`)
        await page.waitForTimeout(300)
        const now = await read(page)
        const after = await page.evaluate(id => document.getElementById(id)?.getBoundingClientRect().top, held.id)
        assert(now.below > 20, `${what}: ${hand} up was pulled back to the end (${JSON.stringify(now)})`)
        assert(now.away && now.arrow, `${what}: ${hand} up shows the arrow (${JSON.stringify(now)})`)
        assert(after != null && Math.abs(after - held.y) <= 2,
          `${what}: ${hand} up, the item read moved ${after - held.y}px`)
        if (process.env.HARNESS_SHOTS)
          await page.screenshot({path: join(process.env.HARNESS_SHOTS, `tail-${path.split("/")[1]}-${width}-${hand}.png`)})

        // The arrow takes it back to the end, which it follows again.
        await page.locator("[data-bottom]:visible").first().click()
        await page.waitForFunction(() => {
          const el = document.getElementById("conversation")
          return el.scrollHeight - el.scrollTop - el.clientHeight < 2
        })
        await grown(page)
        await follows(page, `${what}: follows again after the arrow`)
      }

      // Earlier messages come in while a finger still scrolls: a phone takes
      // no scroll set then, so what is read is held without one, and only
      // once it is still does the page scroll for it. Each piece asked for
      // once: a reader left at the top of it asked for the next, and so on.
      if (touch) {
        assert(await page.evaluate(() => matchMedia("(any-pointer: coarse)").matches), "a finger's page")
        const during = await page.evaluate(async () => {
          const el = document.getElementById("conversation")
          const finger = (type, touches) => {
            const e = new Event(type, {bubbles: true})
            Object.defineProperty(e, "touches", {value: touches})
            Object.defineProperty(e, "changedTouches", {value: [{identifier: 1, target: el, clientX: 100, clientY: 340, pageX: 100, pageY: 340}]})
            el.dispatchEvent(e)
          }
          const kinds = () => [...document.querySelectorAll("#items > [data-kind]")]
          const frames = async n => { while (n--) await new Promise(r => requestAnimationFrame(r)) }
          finger("touchstart", [{clientY: 300}])
          finger("touchmove", [{clientY: 340}])
          const first = kinds()[0].id
          // Measured at once: here a piece can come within a frame or two.
          el.scrollTop = 700
          const item = kinds().find(i => i.getBoundingClientRect().top > 200)
          const y = item.getBoundingClientRect().top, top = el.scrollTop
          const until = Date.now() + 5000
          while (kinds()[0].id === first && Date.now() < until) await frames(1)
          await frames(20)
          const now = item.getBoundingClientRect().top
          const held = el.style.getPropertyValue("--held")
          const out = {loaded: kinds()[0].id !== first, moved: now - y, scrolled: el.scrollTop - top, held}
          finger("touchend", [])
          await new Promise(r => setTimeout(r, 400))
          return {...out, after: item.getBoundingClientRect().top - y, left: el.style.getPropertyValue("--held"), settled: el.scrollTop - top}
        })
        const said = `${what}: earlier under a finger (${JSON.stringify(during)})`
        assert(during.loaded && during.held, said)
        assert(Math.abs(during.moved) <= 2 && during.scrolled === 0, said)
        assert(Math.abs(during.after) <= 2 && !during.left && during.settled > 100, said)
        await page.locator("[data-bottom]:visible").first().click()
        await grown(page)
        await follows(page, `${what}: back at the end`)
      }

      // Scrolled back down by hand to the very end, it follows again.
      await nudge.bar(page)
      await page.waitForTimeout(200)
      await page.evaluate(() => {
        const el = document.getElementById("conversation")
        el.scrollTop = el.scrollHeight
      })
      await grown(page)
      await follows(page, `${what}: follows again at the very end`)
      await page.close()
    }
    await context.close()
  }
  assert.deepEqual(errors, [])
} finally {
  await browser.close()
}
