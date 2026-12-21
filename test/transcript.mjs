// Run after mix assets.build with the :harness_browser tests (see harness.mjs).
import {createRequire} from "node:module"
import assert from "node:assert/strict"

const {webkit} = createRequire(import.meta.url)("playwright-core")
const browser = await webkit.launch()
try {
  for (const touch of [false, true]) {
    const page = await browser.newPage({
      hasTouch: touch, isMobile: touch, viewport: {width: touch ? 390 : 1280, height: 844}
    })
    await page.setContent(`<!doctype html><meta name="viewport" content="width=device-width">
      <div class="chat-column">${process.env.TRANSCRIPT_HTML}</div>`)
    await page.addStyleTag({path: "priv/static/assets/app.css"})

    // The enclosing prose can stretch lines even if code's computed line height is right.
    const lines = await page.locator("pre").first().evaluate(pre => {
      const css = getComputedStyle(pre)
      const height = pre.clientHeight - parseFloat(css.paddingTop) - parseFloat(css.paddingBottom)
      return height / parseFloat(getComputedStyle(pre.querySelector("code")).lineHeight)
    })
    assert(Math.abs(lines - 3) < 0.1, `two lines with a blank between them measured ${lines}`)
    const endInset = await page.locator("pre").last().evaluate(pre => {
      pre.scrollLeft = pre.scrollWidth
      const text = document.createRange()
      text.selectNodeContents(pre.querySelector("code"))
      return pre.getBoundingClientRect().right - text.getBoundingClientRect().right
        - parseFloat(getComputedStyle(pre).paddingRight)
    })
    assert(Math.abs(endInset) <= 1, "the last character should scroll clear of the edge")
    assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth))
    assert.equal(await page.locator("p code").evaluate(el => getComputedStyle(el).display), "inline")

    const rows = page.locator("[data-popout]")
    const signs = () => rows.locator(".popout-sign").evaluateAll(els => els.map(el => getComputedStyle(el).opacity))
    if (touch) {
      assert.deepEqual(await signs(), ["1", "1"])
    } else {
      assert.deepEqual(await signs(), ["0", "0"])
      const box = await rows.last().boundingBox()
      await rows.last().hover()
      assert.deepEqual(await signs(), ["0", "1"])
      assert.deepEqual(await rows.last().boundingBox(), box)
      await page.mouse.move(0, 0)
      // WebKit on macOS includes links in keyboard navigation with Option-Tab.
      await page.keyboard.press(process.platform === "darwin" ? "Alt+Tab" : "Tab")
      assert.deepEqual(await signs(), ["1", "0"])
    }
    await page.close()
  }
} finally {
  await browser.close()
}
