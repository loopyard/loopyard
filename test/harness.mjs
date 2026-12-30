// Run with Playwright WebKit, after mix assets.build:
// NODE_PATH=/path/to/node_modules mix test --only harness_browser test/loopyard_web/harness_browser_test.exs
// Set HARNESS_SHOTS to an existing scratch directory for pictures of the test data.
import {createRequire} from "node:module"
import assert from "node:assert/strict"
import {join} from "node:path"

const {webkit} = createRequire(import.meta.url)("playwright-core")
const [port, id, claude, codex] = process.argv.slice(2)
assert(port && port !== "4040" && process.env.VIEWER_1 && process.env.VIEWER_2)
const site = "http://127.0.0.1:" + port
const url = site + "/agents/" + id
// A plain HTTP request isolates endpoint problems from navigation and the socket.
const check = await fetch(url, {
  headers: {Cookie: "_loopyard2_" + port + "=" + process.env.VIEWER_1},
  redirect: "manual", signal: AbortSignal.timeout(45000)
})
assert.equal(check.status, 200, "initial response")
assert((await check.text()).includes('id="composer"'), "no composer in HTTP response")
const browser = await webkit.launch()
const errors = []
const shot = async (page, name) => {
  if (process.env.HARNESS_SHOTS)
    await page.screenshot({path: join(process.env.HARNESS_SHOTS, name + ".png")})
}
const viewer = async (cookie, touch, width) => {
  const context = await browser.newContext({
    hasTouch: touch, isMobile: touch, colorScheme: "dark", reducedMotion: "reduce", viewport: {width, height: 844}
  })
  await context.addCookies([{url: site, name: "_loopyard2_" + port, value: cookie}])
  context.setDefaultTimeout(18000)
  return context
}
const open = (context, path = "") => openPage(context, "/agents/" + id + path)
const openPage = async (context, path) => {
  const page = await context.newPage()
  page.on("pageerror", e => errors.push(e.message))
  page.on("response", r => { if (r.status() >= 500) errors.push(r.status()) })
  const response = await page.goto(site + path, {waitUntil: "commit", timeout: 60000})
  assert.equal(response.status(), 200)
  const opened = new URL(page.url())
  assert.equal(opened.pathname + opened.search, path)
  await page.waitForSelector(".phx-connected")
  return page
}
const guard = async (page, width, height = 844) => {
  await page.setViewportSize({width, height})
  await page.evaluate(() => new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r))))
  await page.evaluate(() => Promise.allSettled(document.getAnimations()
    .filter(animation => animation instanceof CSSTransition)
    .map(animation => animation.finished)))
  const size = await page.evaluate(() => {
    const root = document.documentElement
    const controls = Array.from(document.querySelectorAll("[phx-value-key]:not([disabled])"))
      .map(el => el.getBoundingClientRect()).filter(r => r.width && r.height)
    return {overflow: root.scrollWidth - root.clientWidth, min: Math.min(1000, ...controls.map(r => r.height))}
  })
  assert(size.overflow <= 1, "page overflow " + JSON.stringify({width, size}))
  assert(size.min >= 44, "small control " + JSON.stringify({width, size}))
}
const ready = p => p.locator('#composer[data-command-ready=true][data-command-token]').waitFor()
const displayed = (p, text) => p.locator("#conversation").getByText(text, {exact: true}).first().waitFor()

let phone
try {
  const first = await viewer(process.env.VIEWER_1, true, 390)
  const second = await viewer(process.env.VIEWER_2, false, 1280)
  // Match the available column, which changes independently of window width.
  const home = await openPage(second, "/home")
  for (const [width, columns] of [[320, 0], [390, 0], [820, 2], [1280, 2], [1440, 2], [2560, 4]]) {
    await guard(home, width)
    const cards = await home.locator("#home-cards").evaluate(grid => {
      const list = [...grid.children]
      const top = item => item.getBoundingClientRect().top
      return {
        columns: grid.scrollWidth > grid.clientWidth ? 0 : list.filter(item => top(item) === top(list[0])).length,
        clipped: list.filter(item => item.scrollWidth > item.clientWidth + 1 || item.scrollHeight > item.clientHeight + 1).map(item => item.id)
      }
    })
    assert.deepEqual(cards, {columns, clipped: []}, "Home at " + width)
  }
  await home.close()
  phone = await open(first)
  const desktop = await open(second)
  await desktop.evaluate(() => {
    const identity = () => document.querySelector("#inference-side-account")?.textContent
    if (!identity()) throw new Error("Missing the agent's Account row")
    window.moveLabels = []
    const observer = new MutationObserver(() => {
      const text = identity()?.replace(/\s+/g, " ").trim()
      if (text?.includes("→") && text !== window.moveLabels.at(-1)) window.moveLabels.push(text)
    })
    observer.observe(document.getElementById("inference-side"), {subtree: true, characterData: true, childList: true})
  })
  const models = await open(second, "/model")
  const settings = await open(second, "/details?view=inference")
  const draft = phone.locator("#composer textarea")
  const attachment = phone.locator('[data-drop-name="notes.txt"]')
  const move = async dest => {
    const choice = '[data-account-choice="' + dest + '"]'
    if (dest === codex) {
      await desktop.locator("#using").click()
      await desktop.locator("#using-menu-account summary").click()
      assert.equal(await desktop.locator("#using-menu-model").isVisible(), false)
      await desktop.locator("#using-menu-account " + choice).click()
      await desktop.locator("#using-menu").waitFor({state: "hidden"})
    } else {
      const accounts = await open(second, "/account")
      await accounts.locator(choice).click()
      await accounts.close()
    }
    // Observe the switch in the other viewer.
    const field = dest === codex ? "collaboration_mode" : "permission"
    // The stop phase itself can take up to 20s before a replacement starts.
    await models.locator("#model-sheet-controls [phx-value-key=" + field + "]").waitFor({state: "attached", timeout: 60000})
  }
  const controls = p => p.locator("#using-menu-controls")
  const modelControls = models.locator("#model-sheet-controls")
  const chat = phone.locator("#conversation")
  await ready(phone)
  await phone.locator("#conversation [data-show-text]").first().tap()
  await draft.fill("Draft for later")
  await phone.locator("#composer input[type=file]").first().setInputFiles({
    name: "notes.txt", mimeType: "text/plain", buffer: Buffer.from("draft file")
  })
  await attachment.waitFor()
  await draft.blur()
  await phone.locator("#conversation").getByText("Inbox check 25", {exact: false}).first().waitFor()
  const position = await chat.evaluate(el => {
    el.scrollTop = 42
    return el.scrollTop
  })
  assert(position > 0)
  await phone.locator("#conversation[data-away]").waitFor()
  await modelControls.locator("[phx-value-key=permission]").waitFor({state: "attached"})
  assert.equal(await modelControls.isVisible(), false)
  await move(codex)
  await displayed(phone, "Recalled bluefin from Claude.")
  await displayed(desktop, "Recalled bluefin from Claude.")
  await controls(phone).locator("[phx-value-key=collaboration_mode]").waitFor({state: "attached"})
  await ready(phone)
  const moveLabels = await desktop.evaluate(() => window.moveLabels)
  assert(!moveLabels.some(text => text.includes("Codex → Codex")), JSON.stringify(moveLabels))
  assert.equal(await draft.inputValue(), "Draft for later")
  assert.equal(await attachment.count(), 1)
  assert(Math.abs((await chat.evaluate(el => el.scrollTop)) - position) <= 1, "lost place in chat")
  await draft.fill("/")
  assert.equal(await phone.locator("#composer [data-files]").count(), 1)
  assert.equal(await phone.locator("#command-palette [role=option]").count(), 0)
  await attachment.tap()
  await attachment.waitFor({state: "detached"})
  await draft.fill("")
  await draft.fill("/")
  const palette = phone.locator("#command-palette")
  await palette.getByText("/status", {exact: true}).waitFor()
  assert.equal(await palette.getByRole("option").count(), 6)
  await guard(phone, 390)
  await shot(phone, "commands")
  await palette.getByText("/status", {exact: true}).tap()
  await displayed(desktop, "Session status")
  await ready(phone)
  assert.equal(await palette.locator("*").count(), 0)

  const picker = phone.locator("#using-menu")
  const model = picker.locator("#using-menu-model")
  const effort = picker.locator("#using-menu-effort summary")
  assert.equal(await phone.locator("#composer #using").count(), 0)
  for (const width of [320, 390]) {
    await guard(phone, width)
    const header = phone.locator("header").filter({has: phone.locator("#using")})
    const title = await header.locator("[data-shell-title]").first().boundingBox()
    const resources = await header.locator("#using").boundingBox()
    assert(title.width > 0 && title.x + title.width <= resources.x)
    assert(resources.height >= 44 && resources.x + resources.width <= width)
    assert(await header.locator("[data-shell-subtitle]").isVisible())
    assert.equal(await header.locator("[data-shell-mark]").isVisible(), width === 390)
  }
  await phone.locator("header #using").tap()
  const machine = picker.locator("#using-menu-machine summary")
  await machine.tap()
  await picker.locator("#using-menu-usage").getByText("Path", {exact: true}).waitFor()
  assert.equal(await model.isVisible(), false)
  assert.equal(new URL(phone.url()).pathname, "/agents/" + id)
  await machine.tap()
  await model.filter({hasText: "Astra"}).waitFor()
  await picker.locator("#using-menu-account summary").filter({hasText: "Codex"}).waitFor()
  assert.equal(await model.locator('[role=menuitemradio]:visible').count(), 2)
  assert.equal(await model.locator('[aria-checked=true]').count(), 1)
  for (const button of await model.getByRole("menuitemradio").all()) {
    const size = await button.boundingBox()
    assert(size.height >= 44 && size.width >= 44)
  }
  await shot(phone, "picker")
  // In landscape this is an anchored popover. Even with session controls,
  // its first row must be reachable and the trigger must stay clear.
  await phone.setViewportSize({width: 812, height: 375})
  const bounds = await picker.boundingBox()
  const trigger = await phone.locator("#using").boundingBox()
  assert(bounds.y >= trigger.y + trigger.height && bounds.y + bounds.height <= 375, JSON.stringify({bounds, trigger}))
  await guard(phone, 390)
  await effort.tap()
  await picker.locator('[aria-label=Effort] button').first().waitFor()
  assert.equal(await model.isVisible(), false)
  await phone.keyboard.press("Escape")
  await picker.waitFor({state: "hidden"})
  await phone.locator("#using").tap()
  await phone.locator('#using-menu [aria-label="Codex model"] [aria-checked=true]').filter({hasText: "Astra"}).waitFor()
  assert.equal(await effort.isVisible(), true)
  assert.equal(await controls(phone).isVisible(), false)
  await phone.locator("#using-menu-session > summary").tap()
  await models.locator("#model-sheet-session > summary").click()
  await controls(phone).locator("[phx-value-key=collaboration_mode]").tap()
  assert.equal(await phone.locator("#using-menu-session > summary").isVisible(), false)
  await controls(phone).locator("[phx-value-choice=plan]").tap()
  await modelControls.locator("[phx-value-key=collaboration_mode]").filter({hasText: "Plan"}).waitFor()
  await settings.locator("#session-side button[popovertarget$=collaboration_mode-pop]").filter({hasText: "Plan"}).waitFor()
  await controls(phone).locator("summary[phx-value-key=mode]").first().tap()
  await phone.locator("#using-menu-controls [phx-value-choice=read-only]").waitFor()
  await guard(phone, 402)
  await shot(phone, "controls")
  // A cancelled permission expansion must never reach the harness.
  const dialog = phone.waitForEvent("dialog", {timeout: 5000})
  const dismiss = dialog.then(async d => {
    await d.dismiss()
    assert.equal(d.type(), "confirm")
    assert.match(d.message(), /unrestricted access/)
  })
  await Promise.all([dismiss, controls(phone).locator("[phx-value-choice=agent-full-access]").tap()])
  await controls(phone).locator("[phx-value-choice=read-only]").tap()
  await modelControls.locator("[phx-value-key=mode]").filter({hasText: "Read-only"}).waitFor()
  await models.locator("#model-sheet-session > summary").click()
  await controls(phone).locator("summary[phx-value-key=mode]").first().tap()
  await phone.keyboard.press("Escape")
  await picker.waitFor({state: "hidden"})
  await phone.locator("#using").tap()
  await model.waitFor()
  // The outer menu closes locally. The previous field's LiveView reply
  // can still be in flight if the next tap comes immediately.
  await picker.locator("details[open]").first().waitFor({state: "detached"})
  await phone.locator("#using-menu-session > summary").tap()
  await controls(phone).locator("summary[phx-value-key=collaboration_mode]").waitFor()
  assert.equal(await controls(phone).locator("details[open]").count(), 0)
  await phone.locator("#using-menu-session > summary").tap()
  await phone.keyboard.press("Escape")
  await settings.locator("#session-side button[popovertarget$="-mode-pop"]").filter({hasText: "Read-only"}).waitFor()
  for (const width of [390, 820, 1440]) {
    await guard(settings, width)
    await guard(models, width)
    await guard(desktop, width)
  }
  await settings.goto(settings.url().replace("view=inference", "view=machine"))
  await settings.locator("#agent-process").scrollIntoViewIfNeeded()
  await shot(settings, "settings")

  // The account picker and Inference must use the same registrations as chat.
  // Avoid a new connection to either provider just to browse these pages.
  for (const [path, name] of [["/inference", "inference"], ["/accounts/new", "providers"]]) {
    const page = await openPage(first, path)
    for (const [kind, maker, cli] of [["claude", "Anthropic", "Claude"], ["codex", "OpenAI", "Codex"]]) {
      const heading = page.locator(name === "inference" ? '[data-provider="' + maker + '"] h3' : "#provider-" + kind)
      await heading.filter({hasText: maker}).filter({hasText: cli}).waitFor()
      await heading.locator("img").evaluate(async img => {
        await img.decode()
        if (!img.naturalWidth || !img.naturalHeight) throw new Error("Provider icon did not load")
      })
    }
    await guard(page, 390)
    await shot(page, name)
    await guard(page, 1440)
    await page.close()
  }
  const create = await openPage(first, "/agents/new?group=Shop")
  const folder = create.locator('input[name="agent[folder]"]')
  const radios = '#new-agent input[name="agent[model]"]'
  // Three lines and Create; each line opens its picker.
  const machineLine = create.locator("#new-machine-line")
  const folderLine = create.locator("#new-folder-line")
  const modelLine = create.locator("#new-model-line")
  assert.equal(await create.locator("#found-pop").count(), 0)
  await guard(create, 320, 568)
  const submit = await create.locator('#new-agent button[type="submit"]').boundingBox()
  assert(submit.y + submit.height <= 568, "Create agent is cut off on a short phone")
  await folderLine.tap()
  await create.locator("#new-folder-pop").waitFor()
  await folder.fill("")
  assert.equal(await folder.inputValue(), "")
  const project = process.env.PROJECT
  await folder.fill(project.slice(0, -4))
  await create.locator("#found").getByText("Storefront", {exact: true}).tap()
  await create.locator("#found").getByText("No folders in here.").waitFor()
  assert.equal(await folder.inputValue(), process.env.LOCAL_PROJECT + "/")
  await create.getByRole("button", {name: "Use this folder", exact: true}).tap()
  await create.locator("#new-folder-pop").waitFor({state: "hidden"})
  await folderLine.getByText("Storefront").waitFor()
  await machineLine.tap()
  await create.locator('#new-machine label:has(input[value="' + process.env.MACHINE + '"])').tap()
  await create.locator("#new-machine-pop").waitFor({state: "hidden"})
  assert.notEqual(await folder.inputValue(), process.env.LOCAL_PROJECT + "/", "a stale local path followed the machine switch")
  await folderLine.tap()
  await create.locator("#far-note").waitFor()
  await folder.fill(project)
  await create.getByRole("button", {name: "Use this folder", exact: true}).tap()
  for (const [account, model, absent] of [[claude, "opus", "gpt-"], [codex, "gpt-6.3-astra", "opus"]]) {
    await modelLine.tap()
    await create.locator("#new-model-pop").waitFor()
    const radio = create.locator('input[name="agent[account_id]"][value="' + account + '"]')
    // An account keeps the picker open: its models are chosen next.
    await create.locator("label").filter({has: radio}).click()
    await create.locator(radios + '[value="' + model + '"]:checked').waitFor({state: "attached"})
    assert.equal(await create.locator(radios + '[value^="' + absent + '"]').count(), 0)
    assert(await create.locator("#new-model-pop").isVisible(), "choosing an account closed the picker")
    await guard(create, 402)
    await guard(create, 1440)
    await create.locator("#new-model-pop").press("Escape")
    assert.equal(await folder.inputValue(), project)
  }
  await modelLine.tap()
  await create.locator("#new-model-pop").waitFor()
  await guard(create, 402)
  await shot(create, "new-agent")
  await create.locator("#new-model label").filter({hasText: "Sol"}).tap()
  await create.locator("#new-model-pop").waitFor({state: "hidden"})
  await modelLine.getByText("Sol").waitFor()
  // Submit twice before the response makes it back to the phone.
  await create.locator("#new-agent").evaluate(form => {
    form.requestSubmit()
    form.requestSubmit()
  })
  await create.locator("#composer textarea").fill("Start the project")
  await create.locator("#composer [aria-label=Send]").tap()
  await displayed(create, "Ready to help.")
  await create.close()

  // Codex's permission can carry just a reference to an earlier tool call.
  // Both viewers must see the actual request before allowing it once.
  await desktop.locator("#composer textarea").fill("check MCP permission")
  await desktop.locator("#composer [aria-label=Send]").click()
  for (const page of [phone, desktop]) {
    const conversation = page.locator("#conversation")
    await conversation.getByText("wants to use loopyard: confirm", {exact: false}).first().waitFor()
    await conversation.getByText("Synthetic receipt check", {exact: false}).first().waitFor()
    assert.equal(await conversation.getByText("wants to use Bash", {exact: false}).count(), 0)
  }
  await guard(phone, 402)
  await shot(phone, "permission")
  await desktop.locator("#conversation [phx-value-answer=allow]").click()
  await displayed(phone, "Permitted once")
  await ready(desktop)
  assert.equal(await phone.locator("#conversation [phx-value-answer=allow]").count(), 0)

  await desktop.locator("#composer textarea").fill("save marigold")
  await desktop.locator("#composer [aria-label=Send]").click()
  await displayed(desktop, "Keeping that for the next agent.")
  await ready(desktop)
  // A command belongs to the session in which it was selected. A model
  // change in a different view can invalidate it before Send is pressed.
  const editor = desktop.locator("#composer textarea")
  await editor.fill("/rev")
  await desktop.locator("#command-palette").getByText("/review", {exact: true}).click()
  await editor.fill("/review last release")
  await models.locator('[aria-label="Codex model"] button').filter({hasText: "Sol"}).click()
  await models.locator("#model-sheet-model [aria-checked=true]").filter({hasText: "Sol"}).waitFor()
  await models.locator("#model-sheet-account summary").filter({hasText: "Codex"}).waitFor()
  // Sol's acknowledgement supplies no effort choices. The old model's
  // levels can still be present between the local change and the reply.
  await models.locator("#model-sheet-effort").waitFor({state: "detached"})
  await desktop.locator("#using-menu-effort").waitFor({state: "detached"})
  await desktop.locator("#using").filter({hasText: "Sol"}).waitFor()
  await ready(desktop)
  await editor.evaluate(box => {
    box.form.requestSubmit()
    box.value = "My next draft"
    box.dispatchEvent(new Event("input", {bubbles: true}))
  })
  const recover = desktop.getByRole("button", {name: "Switch to /review"})
  await recover.waitFor()
  assert.equal(await editor.inputValue(), "My next draft")
  await desktop.reload({waitUntil: "domcontentloaded"})
  await ready(desktop)
  await recover.click()
  assert.equal(await editor.inputValue(), "/review last release")
  await desktop.getByRole("button", {name: "Switch to draft"}).click()
  assert.equal(await editor.inputValue(), "My next draft")
  await editor.fill("")
  await desktop.getByRole("button", {name: "Restore /review"}).click()
  await editor.fill("")
  assert.equal(await desktop.getByText("Review requested", {exact: true}).count(), 0)
  await move(claude)
  await displayed(phone, "Recalled marigold from Codex.")
  await displayed(desktop, "Recalled marigold from Codex.")
  await ready(phone)
  await modelControls.locator("[phx-value-key=permission]").waitFor({state: "attached"})
  assert.equal(await controls(phone).locator("[phx-value-key=mode]").count(), 0)
  assert.equal(await models.getByText("Persistent", {exact: true}).count(), 0)
  await settings.locator("#agent-process").filter({hasText: "Claude Code"}).waitFor()
  assert.deepEqual(errors, [])
} catch (e) {
  if (phone) await shot(phone, "failed").catch(() => {})
  console.error("Browser errors", errors)
  throw e
} finally {
  await browser.close()
}
