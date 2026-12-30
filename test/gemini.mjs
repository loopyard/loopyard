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
// The turn is over: nothing left to stop.
const idle = async page => {
  await page.waitForTimeout(500)
  await page.waitForFunction(() => ![...document.querySelectorAll("[aria-label=Stop]")].some(e => e.offsetParent && !e.disabled),
    null, {timeout: 20000})
}

try {
  if (step === "key") {
    const wide = await open("/accounts/new", 1280, "light")
    await wide.locator("#provider-gemini").click()
    // Google's own CLI gives the address, and Google refuses the made-up code.
    await wide.locator("#google-start button").click()
    const google = wide.locator("#google-open")
    await google.waitFor()
    assert.match(await google.getAttribute("href"), /^https:\/\/accounts\.google\.com\/o\/oauth2\/auth\?.*code_challenge=/)
    await wide.waitForTimeout(400)
    await fits(wide)
    await shot(wide, "google-desktop")
    const phone = await open("/accounts/new/gemini", 390, "dark")
    await phone.locator("#google-open").waitFor()
    await phone.waitForTimeout(400)
    await fits(phone)
    await shot(phone, "google-phone")
    await phone.locator("#google-code input").fill("4/0madeUpCodeNobodyGave")
    await phone.locator("#google-code button").tap()
    await phone.locator("#google-failed", {hasText: "did not accept that code"}).waitFor()
    await fits(phone)
    await shot(phone, "google-refused")

    await wide.locator("#gemini-with-key").click()
    await wide.locator("#gemini-key").waitFor()
    await wide.waitForTimeout(400)
    await fits(wide)
    await shot(wide, "gemini-desktop")

    const page = await open("/accounts/new/gemini/key", 390, "dark")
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

    await say("KEEPSTEPS please")
    await page.getByText("Write the page").first().waitFor()
    await idle(page)
    assert.equal(await page.getByText("update_steps").count(), 0)
    await shot(page, "gemini-steps")

    await say("ASKME please")
    await page.getByText("Which colours?").first().waitFor()
    await page.getByLabel("Red").check()
    await page.getByLabel("Green").check()
    await page.getByLabel("Large").check()
    await page.waitForTimeout(400)
    await fits(page)
    await shot(page, "gemini-question")
    await page.getByRole("button", {name: "Send answer"}).tap()
    await page.getByText("Red, Green").first().waitFor()
    await idle(page)

    // A command left behind, and a word put into the turn it keeps open.
    await say("BACKGROUND please")
    const again = page.getByRole("button", {name: "Allow", exact: true}).last()
    await again.waitFor()
    await again.tap()
    await page.waitForTimeout(1500)
    await shot(page, "gemini-background")
    await say("ALSOTHIS")
    await page.getByText("Heard the second one.").first().waitFor({timeout: 5000})
    await shot(page, "gemini-steered")
    await idle(page)

    await say("HELPER please")
    await page.getByText("Page reader").first().waitFor()
    await page.waitForTimeout(800)
    await fits(page)
    await shot(page, "gemini-helper")
    await idle(page)
    await shot(page, "gemini-end")
    assert.equal(await page.getByText("uncertain").count(), 0)

    const wide = await open("/agents/" + id, 1280, "light")
    await wide.waitForTimeout(600)
    await fits(wide)
    await shot(wide, "gemini-end-desktop")
  }
  assert.deepEqual(errors, [])
} finally {
  await browser.close()
}
