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
- For Markdown fences, measure the actual gap between lines. Inline code in
  a `pre` picks up the taller prose line box even when its computed line
  height is correct. Keep the code block as wide as its longest line and
  check both ends of the scroll on a phone.
- Exercise the toolbar's resource picker on an idle agent and a running one.
  Only the model name belongs beside the agent. Pick a model straight from
  the first view and check the effort choices after the provider replies.
  In wide native windows, check the inspector toggle has its own glass
  both before and after opening the inspector. Try the same models on
  New agent, including a switch of account and reselecting the current
  account on touch WebKit (no radio change event for the latter).
  Close the picker while inside Session settings and reopen it at the overview.
  Check the same choices through the native toolbar item and in a browser.
  A move between accounts of the same provider can leave every status
  field unchanged. Check the account label and the next choice in a second
  open viewer. The agent needs to publish the new session even in this case.
  Check the sheet at tablet widths too. Its rows still need 44px targets.
  Rotate to 812 × 375 with the picker open. The sheet becomes an anchored
  popover there. Its height must fit below the trigger so the top row and
  Back stay visible even with many accounts.

## Draft and queued turns

- Use `Chat.turn_card/1` for the local echo, queue and transcript.
  The rounded composer contains the draft, previews and toolbar. Keep the
  safe area outside the composer. Keep queue controls in a flex header
  so the remove button cannot change the text wrapping.
- LiveView can serialize the form after uploads finish. Keep the submitted
  words and stamp separate from the next editable draft. The server can
  acknowledge storage before the transcript update arrives, so replace the
  echo by stamp when the corresponding card appears.
- In WebKit, submit during a running turn, type again immediately, reload,
  then release the queue. Check for exactly one sent turn and an intact
  second draft. Scope message selectors to `#items` to skip the sidebar.
- For a long paste, check both a multiline report and a single unbroken
  line. Keep the original out of the initial chat HTML and the full text
  in the agent's input. Check that expanding fetches it once, that the
  first line clears the toolbar, and that Show less works from either end.
  Use the scroller's scroll padding when moving to the card. Its top is
  behind the toolbar in a phone browser. Check for just one visible Show
  all control before and after connecting. A flex utility can override
  the browser's hidden attribute on the fallback link. On iOS check the
  accessibility tree too. WebKit can expose both a summary and its inner
  text as buttons. Give the summary the name and hide only the inner text
  from accessibility.

## Files in the box

- LiveView's chunk reader has no `onerror`: a File WebKit can no longer
  read (an app updated under it) uploads forever. Every file is read
  whole (`sift`) before it is given, at `fresh`, and after a pick with
  the +. One that fails is left out with a line over the box
  (`files_left_out`).
- LiveView's client holds a submit back until the form's uploads finish
  (`scheduleSubmit`), so the server never hears a send waiting on a
  stuck file. The hook watches each tile's `data-progress` and says so
  on the card after `data-upload-stall` ms. When the last preflighted
  upload is cancelled, LiveView drops that held submit silently, so
  `release()` sends again with the stamp.
- While a submit is held, LiveView disables the form's buttons and
  app.css turns their pointer events off. The ✕ is outside the form
  (`form="unattached"`) and is exempt in app.css. Without that, a
  stuck file had no way out.
- The tray (IndexedDB, by agent) is the one list of an agent's files.
  The box starts from it at mount, and every change to the box goes
  through one queue (`queue` in the hook), so a file given while the box
  is still reading the tray, or during `fresh`, is added, never written
  over. Nothing goes up to the server before `fresh`.
- A drop on an agent's row never navigates: into its box if it is on
  this page, else `tray.add`. In the app the sidebar pane sends it over
  `shellBus` to the main pane, which decides. Following the row of the
  agent already open reloaded its page under the files on their way.
- A file dropped where nothing takes it is cancelled on `window`
  (`dropEffect = "none"`). Otherwise the web view opens the file in
  the page's place.
- Make a copy for upload from the bytes `sift` has just read, never
  `new File([f])`. A copy of a tray file only points at it, and
  LiveView's read then failed (`WebKitBlobResource error 1`).
- Test with `test/composer_files.mjs` (harness_browser). Playwright's
  WebKit keeps no Blobs in IndexedDB in a private context, so use a
  persistent profile or the tray stays silently empty.

## Scrolling (the Scroll hook)

- The window on the conversation is `Chat.Window` (server) and
  `Chat.conversation/1` (markup), shared by the agent page and a watch
  link's page. Change paging there, never in one page. A watch link drew
  every item (400, 2 MB of HTML) and sat at the top until it connected.
- The stream's last child is `#items-empty`, not the newest item: select
  `#items > [data-kind]` and take the last of those.
- Earlier messages load by an IntersectionObserver on the scroller
  (`root: el`, `rootMargin: 1500px`), not a scroll listener.
- Observe the **content's** size too (ResizeObserver on `el.firstElementChild`).
  Unobserved, a picture loading or a late row changed the height silently,
  the next swipe read as a page reshape, and it snapped to the end.
- After an ask for earlier messages: re-watch when the reply comes, when it
  gives up (5 s), and on `reconnected()`. A lost reply once left `asking`
  stuck and nothing loaded again.
- On a phone the browser's anchoring does nothing while a finger or its fling
  scrolls, though `CSS.supports` says it has it, and a `scrollTop` set then is
  dropped too. Each piece put above left the reader at its top and asked for
  the next. With `any-pointer: coarse` the hook keeps the place: `--held`
  shifts the content while it moves and becomes scroll once it is still.
  Headless WebKit does not show this; fling hard on the iOS simulator, on a
  copy of a long real conversation with output streaming in. A made-up chat
  passed while the real one still jumped.
- A page made shorter near its end has its `scrollTop` pulled up by the
  browser at the first measurement. Read it before the change, or use the
  hook's own record (`stood`).
- Elsewhere the browser keeps the reader's place (`overflow-anchor`, WebKit
  27+). The hook only fixes it where anchoring is unsupported, or at
  `scrollTop` 0 (no browser anchors there), or when a queued message
  moves into the transcript. Read midway through an expanded paste while
  another window sends it. WebKit can follow the queue down by the full
  height of the paste. Keep the same line across that move. Turning off
  anchoring for the queue also lets streaming replies push the line away.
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

On a landscape 13-inch iPad, opening the keyboard can pan the document
498 points while only 448 remain for the page. To exercise the fallback,
suppress document scroll and visual viewport events in a fixture, keep
window resize, tap Message, type and rotate. Both the draft and transcript
must remain visible. Run test/keyboard.mjs against the built JS for a
repeatable WebKit check. The inner transcript keeps its own scroll position.

Also test a real first send against a scripted demo agent. Tap Message,
type, send, tap Message again, and type a second draft. Check the first
text in the agent log and the next draft in a screenshot. An active field
and a visible keyboard can both pass while the entire pane is blank.
Compare native contentOffset to innerHeight and scrollY. Both web readings
can be zero while the native offset is 498. A plain scrollTo(0, 0) then
does nothing.

## Panes in the app

The app's screens have `window.shellBus` (phones too). The LiveSocket sends
`panes: !!window.shellBus` as a connect param; the server then leaves the
page's own side columns empty (`@panes`), because the app draws them as
native panes with a web view each. Hide those empty copies in both `html.shell-panes` and
`html.shell-native`. A landscape iPhone stays compact above the browser's
768px breakpoint. Check both rotations with a closed and open drawer.
A browser still gets the columns.

## Pop-outs (a turn, a step, a command, a sub-agent)

- Every row that opens one is a link with `data-shell="window"`,
  `target="_blank"` and `UI.popout_sign/1`: a window of its own on the Mac, a
  sheet on a phone and an iPad, a tab in a browser. Never `sheet` for these
  (that one is attached to the window), and never a bare `_blank` (the app
  pushes it in the pane).
- A stack can hold several `data-popout` links. Hover or focus one row at a
  time and check that only its sign appears, without moving text. Keep the
  cue on touch devices.
- A pop-out page draws no rail. A page that declares a sidebar opens split on
  the Mac. Hyperkit 0.36.5 opens a `window` page alone, never from the
  remembered sidebar, so nothing folds after it shows.
- The page is `TurnLive`, `TaskLive` or `ItemLive` with `items ... book`
  (`Chat.Book`): every step written out, nothing folded or boxed. It follows
  the end like the chat (`focus` with `follow`, the Scroll hook). With no
  message box, the "Go to the latest" button sits past the text's right edge
  when the window is wide, and centred when it is narrow (`.to-latest`).
- Inside a `whitespace-pre*` block, every line is its own element and nothing
  sits between them; text goes on the tag's line (`phx-no-format`).
  Otherwise the page's own indenting shows in the block.

## The turn bar (`waiting/1` in agent_live.ex)

- `busy` = Claude's turn is going **or** a sub-agent/background command is
  (`@going`). Busy draws the spark live (colour, newest bar breathing); idle
  draws it grey. Only Claude's own turn can be stopped from it.
- Stop sends a numbered interrupt. Check the agent log for its input number
  (`x`) and a subsequent `taken` at or above that number. The runner requires
  consecutive input, so a missing earlier line can block Stop. Resend the
  outstanding lines in order. Only a closed turn means the turn ended.
- The spark is ten one-minute bars, **newest on the left**, counted from
  real steps (every `{:put, _}` the reader makes, sub-agents included) and
  sent to screens once a minute. Motion only from real data.
- The sidebar row's words come from `Look.status_words/1`, with the same rule:
  a turn over with work still going says what is going, not "Ready".

## Generated files

Use `attach_file` on Claude and Codex. Call it without arguments for the
session's temporary directory, copy the finished file there, then call
with its name. Each file is limited to 30 MB. The chat stores the bytes
by agent and hash. A phone opens a PDF or image for preview and uses the
download action for Save to Files or sharing. A running session needs a
new MCP process to see newly added tools.

## Pictures

- Codex sends viewed screenshots as local resource links and generated
  images as inline bytes. Check both through the real ACP bridge in
  `codex_pages_test.exs`. An existing Codex process keeps the bridge it
  started with across server deploys.

- Drawn from a copy the width the page needs: `?w=160|320|480|640|960` with a
  `srcset` (`Loopyard.ImageDelivery.srcset/3`), `sizes="8rem"` in a grid.
- Copies are made **by width** (`<sha>.w480.png`). Bounded on the longer side,
  a tall screenshot came out a sliver and was stretched blurry in its square.
- Responses are `immutable` for a year: changing what a URL returns means
  changing the URL.
- Quick preview (`data-shell-share`) opens the original, no `w`.

## Checking

Every change here: loopyard-verify, in WebKit, at a phone and a desktop width;
anything about the keyboard, on a TestFlight build.

## Inline screenshots

Use the shared chat image renderer for harness screenshots. Keep one keyed
`img` per distinct artifact in the native preview grid. Put the key on the
image itself so LiveView can retain it as steps arrive. Browser links and
native window links still need their anchor. Use the artifact controller
and `Hyperkit.Images` widths for inline copies. Keep the full-size candidate
available to Quick Look. Check WebKit's `currentSrc` and network requests at
3x on a phone as well as 1x on desktop. At 3x a 390-point slot can select
the original unless the inline size hint accounts for pixel density.
