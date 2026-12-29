// The whole of Gemini in WebKit: test/loopyard_web/gemini_browser_test.exs starts it.
import {createRequire} from "node:module"
import assert from "node:assert/strict"
import {join} from "node:path"

const {webkit} = createRequire(import.meta.url)("playwright-core")
const [step, port, id] = process.argv.slice(2)
assert(port && port !== "4040" && process.env.VIEWER)
const site = "http://127.0.0.1:" + port
const browser = await webkit.launch()
const errors = []
const open = async (path, width, colorScheme) => {
  const phone = width < 600
  const context = await browser.newContext({
    hasTouch: phone, isMobile: phone, colorScheme, reducedMotion: "reduce", viewport: {width, height: 844}
  })
  await context.addCookies([{url: site, name: "_loopyard2_" + port, value: process.env.VIEWER}])
  context.setDefaultTimeout(30000)
  const page = await context.newPage()
  page.on("pageerror", e => errors.push(e.message))
  await page.goto(site + path, {waitUntil: "commit"})
  await page.waitForSelector(".phx-connected")
  return page
}
const shot = async (page, name) => {
  if (process.env.HARNESS_SHOTS) await page.screenshot({path: join(process.env.HARNESS_SHOTS, name + ".png")})
}
const fits = async page =>
  assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), "wider than the screen")

try {
  if (step === "key") {
    const wide = await open("/accounts/new", 1280, "light")
    await wide.locator("#provider-gemini").click()
    await wide.locator("#gemini-key").waitFor()
    await wide.waitForTimeout(400)
    await fits(wide)
    await shot(wide, "gemini-desktop")

    const page = await open("/accounts/new/gemini", 390, "dark")
    const button = page.locator("#gemini-key button")
    await page.locator("#gemini-key input").fill(process.env.BAD_KEY)
    await button.tap()
    await page.locator("#gemini-key-error").waitFor()
    await fits(page)
    await shot(page, "gemini-refused")
    await page.locator("#gemini-key input").fill(process.env.GOOD_KEY)
    await button.tap()
    await page.waitForURL(url => !url.pathname.startsWith("/accounts/new/gemini"))
  } else {
    const page = await open("/agents/" + id, 390, "dark")
    const say = async text => {
      await page.locator("#composer textarea").fill(text)
      await page.locator("#composer [aria-label=Send]").tap()
    }
    await say("Say hello")
    await page.getByText("Hello there.").first().waitFor()
    await say("RUNTOOL please")
    const allow = page.getByRole("button", {name: "Allow", exact: true}).last()
    await allow.waitFor()
    await page.waitForTimeout(400)
    await shot(page, "gemini-ask")
    await allow.tap()
    await page.getByText("Done: the tool ran.").first().waitFor()
    await page.waitForTimeout(400)
    await fits(page)
    await shot(page, "gemini-done")
  }
  assert.deepEqual(errors, [])
} finally {
  await browser.close()
}
