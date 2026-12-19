// A command is input for the current process. Bind a picked draft and any
// in-flight submission to its generation, including across a page reload.
export function commandPicker(hook, form, box) {
  const menu = form.querySelector("[data-commands]")
  const key = "command:" + form.dataset.agent
  let generation = form.dataset.commandToken
  let selection, timer, sequence = 0, active = -1, items = [], page = 0, pages = 0
  try { selection = JSON.parse(localStorage.getItem(key) || "null") } catch (_) {}

  function remember(pick) {
    selection = pick
    try {
      if (pick) localStorage.setItem(key, JSON.stringify(pick))
      else localStorage.removeItem(key)
    } catch (_) {}
  }

  function close() {
    clearTimeout(timer)
    sequence++
    active = -1
    items = []
    box.removeAttribute("aria-activedescendant")
    box.removeAttribute("aria-controls")
    if (menu) {
      menu.hidden = true
      menu.replaceChildren()
    }
  }

  function match() {
    if (!selection || box.value.split(/\s/, 1)[0] !== selection.name) return null
    return selection.generation
  }

  // A refusal can arrive after the person started another draft. Keep
  // those drafts separate. One button, only while there is text to recover.
  const unsentKey = "unsent-" + key
  let unsent = [], restoreButton
  try {
    const saved = JSON.parse(localStorage.getItem(unsentKey) || "[]")
    if (Array.isArray(saved)) unsent = saved.filter(draft => typeof draft?.text === "string")
  } catch (_) {}

  function storeDrafts() {
    try {
      if (unsent.length) localStorage.setItem(unsentKey, JSON.stringify(unsent))
      else localStorage.removeItem(unsentKey)
    } catch (_) {}
    recovery()
  }

  function restore({text, command}) {
    remember(command ? {name: text.split(/\s/, 1)[0], generation: command} : null)
    box.value = text
    box.dispatchEvent(new Event("input", {bubbles: true}))
    close()
  }

  function hasFiles() {
    return hook.held?.length || form.querySelector("[data-files]")
  }

  function recovery() {
    if (!unsent.length) {
      restoreButton?.remove()
      restoreButton = null
      return
    }
    if (!restoreButton) {
      restoreButton = document.createElement("button")
      restoreButton.type = "button"
      restoreButton.className = "focus-ring block min-h-11 max-w-full truncate px-near text-meta font-medium disabled:opacity-60"
      restoreButton.addEventListener("click", () => {
        if (hasFiles() || !unsent.length) return
        const next = unsent.shift()
        if (box.value) unsent.push({text: box.value, command: match()})
        restore(next)
        storeDrafts()
        box.focus()
      })
      box.after(restoreButton)
    }
    const first = unsent[0]
    const name = first.command ? first.text.split(/\s/, 1)[0] : "draft"
    restoreButton.disabled = !!hasFiles()
    restoreButton.textContent = restoreButton.disabled ? "Send or remove files to restore " + name :
      (box.value ? "Switch to " : "Restore ") + name
  }

  function available() {
    return generation && !hasFiles() &&
      form.dataset.commandReady === "true" && document.activeElement === box && !hook.gone
  }

  function pick(index, insert = false) {
    const item = items[index]
    if (!item || !available() || generation !== form.dataset.commandToken) return close()
    close()
    const edit = insert || item.hint || item.name.startsWith("$") ||
      ["/clear", "/logout", "/reset", "/exit"].includes(item.name)
    remember({name: item.name, generation})
    box.value = item.name + (edit ? " " : "")
    box.dispatchEvent(new Event("input", {bubbles: true}))
    close()
    if (!edit) form.requestSubmit()
    else box.focus()
  }

  function show(result, cursor) {
    close()
    if (!result.matches?.length) return
    const matches = result.matches
    items = matches
    page = result.page || 0
    pages = result.pages || 1
    const list = document.createElement("div")
    list.setAttribute("role", "listbox")
    list.setAttribute("aria-label", "Commands and skills")
    list.id = "command-options"
    menu.append(list)
    box.setAttribute("aria-controls", list.id)
    matches.forEach((item, index) => {
      const button = document.createElement("button")
      button.type = "button"
      button.tabIndex = -1
      button.id = "command-option-" + index
      button.setAttribute("role", "option")
      button.setAttribute("aria-selected", "false")
      button.className = "focus-ring flex min-h-11 w-full items-center gap-near rounded-lg px-mid py-near text-left text-body hover:bg-black/5 aria-selected:bg-black/5 dark:hover:bg-white/10 dark:aria-selected:bg-white/10"
      const name = document.createElement("span")
      name.className = "max-w-full truncate font-medium"
      name.textContent = item.name
      button.append(name)
      if (item.description || item.hint) {
        const detail = document.createElement("span")
        detail.className = "min-w-0 flex-1 truncate text-meta text-neutral-500 dark:text-neutral-400"
        detail.textContent = item.hint || item.description
        button.append(detail)
      }
      button.title = [item.name, item.hint, item.description].filter(Boolean).join(" ")
      button.addEventListener("mousedown", event => event.preventDefault())
      button.addEventListener("click", () => pick(index))
      list.append(button)
    })
    if (pages > 1) {
      const nav = document.createElement("div")
      nav.className = "flex items-center justify-between text-meta"
      const change = (label, delta) => {
        const button = document.createElement("button")
        button.type = "button"
        button.tabIndex = -1
        button.className = "focus-ring min-h-11 px-mid font-medium disabled:opacity-40"
        button.textContent = label
        button.disabled = page + delta < 0 || page + delta >= pages
        button.addEventListener("mousedown", event => event.preventDefault())
        button.addEventListener("click", () => load(page + delta))
        nav.append(button)
      }
      change("Previous", -1)
      const counter = document.createElement("span")
      counter.setAttribute("role", "status")
      counter.textContent = (page + 1) + " of " + pages
      nav.append(counter)
      change("Next", 1)
      menu.append(nav)
    }
    menu.hidden = false
    menu.scrollTop = 0
    if (cursor) highlight(cursor > 0 ? 0 : items.length - 1)
  }

  function load(index, cursor = 0) {
    if (!available() || !window.liveSocket.isConnected()) return close()
    const request = ++sequence
    const query = box.value
    hook.pushEvent("commands", {generation, query, page: index}, result => {
      if (request === sequence && available() && query === box.value) show(result, cursor)
    })
  }

  function refresh() {
    close()
    recovery()
    if (selection && !match()) remember(null)
    const query = box.value
    if (!menu || !available() || !/^[/$][^\s/]{0,120}$/.test(query)) return
    timer = setTimeout(() => load(0), 65)
  }

  function navigate(event) {
    if (event.isComposing || !items.length || event.shiftKey || event.metaKey || event.ctrlKey || event.altKey) return
    if (event.key === "Escape") return close()
    if (event.key === "Enter" && active < 0) return
    if (!["ArrowDown", "ArrowUp", "PageUp", "PageDown", "Enter", "Tab"].includes(event.key)) return
    event.preventDefault()
    event.stopImmediatePropagation()
    if (event.key === "Tab") return pick(Math.max(0, active), true)
    if (event.key === "Enter") return pick(active)
    const delta = event.key.endsWith("Down") ? 1 : -1
    const boundary = active >= 0 && (active + delta < 0 || active + delta >= items.length)
    if (pages > 1 && (boundary || event.key.startsWith("Page")))
      return load((page + delta + pages) % pages, delta)
    highlight(active < 0 ? (delta === 1 ? 0 : items.length - 1) : (active + delta + items.length) % items.length)
  }

  function highlight(index) {
    const rows = menu.firstChild.children
    if (active >= 0) rows[active].setAttribute("aria-selected", "false")
    active = index
    const row = rows[active]
    row.setAttribute("aria-selected", "true")
    box.setAttribute("aria-activedescendant", row.id)
    if (row.offsetTop < menu.scrollTop) menu.scrollTop = row.offsetTop
    else if (row.offsetTop + row.offsetHeight > menu.scrollTop + menu.clientHeight)
      menu.scrollTop = row.offsetTop + row.offsetHeight - menu.clientHeight
  }

  box.addEventListener("input", refresh)
  box.addEventListener("focus", refresh)
  box.addEventListener("blur", close)
  box.addEventListener("keydown", navigate, true)

  return {
    match, close,
    submitted() { close(); remember(null) },
    refused(text, command) {
      if (!box.value && !hasFiles()) return restore({text, command})
      unsent.push({text, command})
      storeDrafts()
    },
    updated() {
      recovery()
      if (generation !== form.dataset.commandToken || !available()) {
        generation = form.dataset.commandToken
        close()
      }
    }
  }
}
