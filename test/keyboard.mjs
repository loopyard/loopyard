// After mix assets.build, run with Playwright's WebKit installed:
// NODE_PATH=/path/to/node_modules node test/keyboard.mjs
import {createRequire} from "node:module"
import assert from "node:assert/strict"
const {webkit} = createRequire(import.meta.url)("playwright-core")
const browser = await webkit.launch()
try {
  for (const [width, height, remaining, app] of [
    [1096, 946, 448, true], [390, 810, 460, true], [1280, 900, 570, false]
  ]) {
    const page = await browser.newPage({viewport: {width, height}})
    // Hold a document pan beyond the focus timeout and drop the scroll
    // and visual viewport notifications. Only window resize gets through.
    await page.setContent(`<!doctype html><html class="${app ? "app" : ""}">
      <meta name="csrf-token" content="test">
      <body style="height:3000px"><main class="h-page">
        <div id="history" style="height:80px;overflow:auto"><div style="height:900px"></div></div>
        <form id="composer"><textarea style="position:fixed;bottom:0">draft</textarea></form></main></body></html>`)
    await page.evaluate(() => {
      for (const target of [window, visualViewport]) {
        target.addEventListener("scroll", e => e.stopImmediatePropagation())
      }
      visualViewport.addEventListener("resize", e => e.stopImmediatePropagation())
    })
    await page.addScriptTag({path: "priv/static/assets/app.js"})
    await page.focus("textarea")
    await page.waitForTimeout(100)
    const offset = height - remaining
    await page.evaluate(y => {
      document.querySelector("#history").scrollTop = 140
      window.scrollTo(0, y)
    }, offset)
    assert.equal(await page.evaluate(() => scrollY), offset)
    await page.setViewportSize({width, height: remaining})
    await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() => resolve()))))
    assert.deepEqual(await page.evaluate(() => [
      scrollY, document.querySelector("#history").scrollTop, document.activeElement.value
    ]), [app ? 0 : offset, 140, "draft"])
    // With the entire view panned away even scrollY reads zero. Simulate
    // those readings with a real offset and check the actual scroll root.
    const afterSend = await page.evaluate(async y => {
      const root = document.documentElement
      root.style.minHeight = "100%"
      document.querySelector(".h-page").style.height = "448px"
      document.activeElement.value = "next draft"
      window.scrollTo(0, y)
      Object.defineProperty(window, "innerHeight", {value: 0})
      Object.defineProperty(window, "scrollY", {value: 0})
      dispatchEvent(new Event("resize"))
      await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() => resolve())))
      return [document.scrollingElement.scrollTop, root.style.minHeight,
        document.activeElement.value, document.querySelector("#history").scrollTop]
    }, offset)
    assert.deepEqual(afterSend, [app ? 0 : offset, "100%", "next draft", 140])
    await page.close()
  }
} finally {
  await browser.close()
}
