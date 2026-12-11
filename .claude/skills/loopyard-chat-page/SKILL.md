---
name: loopyard-chat-page
description: The agent page's conversation, message box, turn bar and pictures: how they are built (plain HTML first, a little JS), and the traps each fix paid for. Load before changing agent_live.ex, chat.ex, UI.focus, or the Scroll/Composer hooks in app.js.
---

# The chat page

The rule that came out of every jank bug: **the closer to plain HTML, the
fewer bugs.** Reach for a browser feature before a hook, and a hook before a
workaround. Each line below was a bug on the phone.

## Shape

- `UI.focus/1`: `#conversation` is the scroller; the message box (`foot`) is
  its **sibling**, not inside it. Rules that react to the reader being away
  from the end reach the foot with `[data-away] ~ *`.
- The `+` is a `<label>` around a real `live_file_input`: no menu, no JS.
- The textarea grows with `field-sizing: content`; `Composer.size()` only runs
  where that is unsupported.
- `html { touch-action: manipulation }`: a quick second tap (Send) never zooms.
- A running step shows only after a second (`.shows-late`, CSS only): a quick
  step never flashes a "Bash" row.

## Scrolling (the Scroll hook)

- Earlier messages load by an IntersectionObserver on the scroller
  (`root: el`, `rootMargin: 1500px`), not a scroll listener.
- Observe the **content's** size too (ResizeObserver on `el.firstElementChild`).
  Unobserved, a picture loading or a late row changed the height silently,
  the next swipe read as a page reshape, and it snapped to the end.
- After an ask for earlier messages: re-watch when the reply comes, when it
  gives up (5 s), and on `reconnected()`. A lost reply once left `asking`
  stuck and nothing loaded again.
- The browser keeps the reader's place (`overflow-anchor`, WebKit 27+). The
  hook only fixes the place itself where anchoring is unsupported, or at
  `scrollTop` 0 (no browser anchors there).
- Keeping the place across a reconnect was tried and shelved: LiveView calls
  `params` again for every nested view's join, and `disconnected()` is not
  called on a clean close, so the page could not tell a reconnect from a
  visit. Do not retry without a test that reconnects reliably.

## The keyboard in the app

WebKit moves the document to reveal the box. Hyperkit's `settle()`
(`hyperkit/elixir/priv/static/shell.js`, called from app.js with
`page: ".h-page"`) puts it back and runs **in the app too**. Without it: the box at the top over a blank
page. A native hold of the document's scroll view (Hyperkit 0.33.0) passed the
simulator and failed on the phone; it was pulled in 0.33.1. Don't move this
to native without a device test.

## Panes in the app

The app's screens have `window.shellBus` (phones too). The LiveSocket sends
`panes: !!window.shellBus` as a connect param; the server then leaves the
page's own side columns empty (`@panes`), because the app draws them as
native panes with a web view each. Safe because the columns show only at
768px and up, exactly where the app sets `html.shell-panes`; see
plans/hyperkit-seam.md for the cleaner signal. A browser still gets the
columns.

## The turn bar (`waiting/1` in agent_live.ex)

- `busy` = Claude's turn is going **or** a sub-agent/background command is
  (`@going`). Busy draws the spark live (colour, newest bar breathing); idle
  draws it grey. Only Claude's own turn can be stopped from it.
- The spark is ten one-minute bars, **newest on the left**, counted from
  real steps (every `{:put, _}` the reader makes, sub-agents included) and
  sent to screens once a minute. Motion only from real data.
- The sidebar row's words come from `Look.status_words/1`, with the same rule:
  a turn over with work still going says what is going, not "Ready".

## Pictures

- Drawn from a copy the width the page needs: `?w=160|480|960` with a
  `srcset` (`Hyperkit.Images.srcset/1`), `sizes="8rem"` in a grid.
- Copies are made **by width** (`<sha>.w480.png`). Bounded on the longer side,
  a tall screenshot came out a sliver and was stretched blurry in its square.
- Responses are `immutable` for a year: changing what a URL returns means
  changing the URL.
- Quick preview (`data-shell-share`) opens the original, no `w`.

## Checking

Every change here: loopyard-verify, in WebKit, at a phone and a desktop width;
anything about the keyboard, on a TestFlight build.
