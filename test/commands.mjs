// With Playwright WebKit installed, NODE_PATH=/path/to/node_modules node test/commands.mjs
import {createRequire} from "node:module"
import {readFileSync} from "node:fs"
import assert from "node:assert/strict"

const {webkit} = createRequire(import.meta.url)("playwright-core")
const picker = readFileSync("assets/js/commands.js", "utf8").replace("export function", "function")
const browser = await webkit.launch()
try {
  for (const touch of [false, true]) {
    const page = await browser.newPage({
      viewport: touch ? {width: 390, height: 460} : {width: 1280, height: 800},
      hasTouch: touch, isMobile: touch
    })
    page.setDefaultTimeout(8000)
    const errors = []
    page.on("pageerror", e => errors.push(e.message))
    await page.setContent('<meta name="viewport" content="width=device-width">' +
      '<form data-agent="test" data-command-token="first" data-command-ready="true">' +
      '<div data-commands hidden></div><textarea></textarea></form>')
    await page.addScriptTag({content: picker})
    await page.evaluate(() => {
      window.liveSocket = {isConnected: () => true}
      const form = window.form = document.querySelector("form")
      const box = window.box = document.querySelector("textarea")
      window.sent = []
      window.requests = []
      window.control = commandPicker({pushEvent(event, params, reply) {
        requests.push(params)
        const all = ["/status", "/compact", "/review", "/goal", "/plan", "/mcp", "$imagegen", "/logout"]
        const found = all.filter(name => name.includes(params.query.substring(1)))
        const entries = found.slice(params.page * 6, params.page * 6 + 6)
        const result = {matches: entries.map(name => ({
          name, hint: name === "/review" ? "branch" : "", description: "<img src=invalid>"
        })), page: params.page, pages: Math.ceil(found.length / 6)}
        if (params.query === "/slow") window.late = () => reply({matches: [{name: "/old"}]})
        else reply(result)
      }}, form, box)
      form.addEventListener("submit", e => {
        e.preventDefault()
        sent.push([box.value, control.match()])
        control.submitted()
        box.value = ""
      })
    })
    const box = page.locator("textarea")
    const select = async text => {
      const choice = page.getByRole("button", {name: text}).or(page.getByRole("option", {name: text}))
      if (touch) await choice.tap()
      else await choice.click()
    }
    await box.focus()
    await box.fill("/")
    await page.getByText("1 of 2").waitFor()
    assert.equal(await page.getByRole("option").count(), 6)
    assert.equal(await page.locator("img").count(), 0)
    await select("Next")
    await page.getByText("2 of 2").waitFor()
    assert.equal(await page.getByRole("option").count(), 2)
    await select("$imagegen")
    assert.equal(await box.inputValue(), "$imagegen ")
    assert.equal(await page.evaluate(() => control.match()), "first")
    await box.fill("/rev")
    await page.getByRole("option").waitFor()
    await box.press("Tab")
    assert.equal(await box.inputValue(), "/review ")
    await box.fill("/review changes")
    await page.evaluate(() => {
      form.dataset.commandToken = "second"
      control.updated()
    })
    assert.equal(await page.evaluate(() => control.match()), "first")
    await box.fill("/slow")
    await page.waitForFunction(() => window.late)
    await box.fill("/stat")
    await page.getByRole("option", {name: "/status"}).waitFor()
    await page.evaluate(() => late())
    await select("/status")
    assert.deepEqual(await page.evaluate(() => sent), [["/status", "second"]])
    await box.fill("/")
    await page.getByText("1 of 2").waitFor()
    await box.press("PageDown")
    await page.getByText("2 of 2").waitFor()
    await box.press("ArrowDown")
    await box.press("Enter")
    assert.equal(await box.inputValue(), "/logout ")
    assert.equal(await page.evaluate(() => sent.length), 1)
    await box.fill("/")
    await page.getByText("1 of 2").waitFor()
    await box.press("Escape")
    assert.equal(await page.locator("[data-commands] *").count(), 0)
    await box.fill("/status")
    await page.getByRole("option").waitFor()
    await page.evaluate(() => {
      form.dataset.files = "true"
      const marker = document.createElement("div")
      marker.setAttribute("data-files", "")
      form.append(marker)
      control.updated()
    })
    assert.equal(await page.locator("[data-commands] *").count(), 0)
    await box.fill("My next draft")
    await page.evaluate(() => control.refused("/review last release", "first"))
    assert.equal(await box.inputValue(), "My next draft")
    assert(await page.getByRole("button", {name: "Send or remove files to restore /review"}).isDisabled())
    await page.evaluate(() => {
      form.querySelector("[data-files]").remove()
      control.updated()
    })
    await select("Switch to /review")
    assert.equal(await box.inputValue(), "/review last release")
    assert.equal(await page.evaluate(() => control.match()), "first")
    await select("Switch to draft")
    assert.equal(await box.inputValue(), "My next draft")
    assert.equal(await page.evaluate(() => control.match()), null)
    await box.fill("")
    await select("Restore /review")
    assert.equal(await box.inputValue(), "/review last release")
    assert.equal(await page.getByRole("button").count(), 0)
    await box.fill("")
    await page.evaluate(() => control.refused("/goal private release", "first"))
    assert.equal(await box.inputValue(), "/goal private release")
    assert.equal(await page.evaluate(() => control.match()), "first")
    assert.equal(await page.evaluate(() => sent.length), 1)
    assert.deepEqual(errors, [])
    await page.close()
  }
} finally {
  await browser.close()
}
