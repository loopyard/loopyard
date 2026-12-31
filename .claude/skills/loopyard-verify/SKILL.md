---
name: loopyard-verify
description: How to see a Loopyard change working before calling it done: headless WebKit (the engine the phone uses), desktop and phone widths in a browser, the iOS simulator with the real app, and reproducing a bug from a real agent's record. Load before saying a UI or chat change works.
---

# Seeing it work

Tests prove the markup; they do not prove the page. Every chat bug of
December 2026 passed `mix test`. A change to the page is done when it was
seen in the engine and the size it broke in. ui-build covers how to measure.

## Which tool for which bug

| the bug is about | use |
|---|---|
| layout, spacing, a desktop or phone width in a browser | `agent-browser` (skill), at 1280 and 390 wide |
| scrolling, loading earlier messages, anchoring, timing, WebKit-only behaviour | Playwright WebKit, headless |
| the app: the title bar, the split, the keyboard, panes, a native sheet | the iOS simulator (or the Mac app) with the real build |
| "the bars/status look wrong" | the agent's record (below), before touching the page |

Always test against the demo server (loopyard-ship), never :4040.

When running the demo alongside `mix test`, keep the three ports starting
at `LOOPYARD_TEST_PORT` clear. The guide uses the next number and the
machine link uses the one after that. A collision on the machine link can
let the web listener start while runner tests time out in setup. The
test agent port range starts 1,000 above the test port and spans 20 ports.

Run `mix test test/loopyard_web/stay_signed_in_test.exs` by itself or in the
full suite. Mixing a `file:line` selector for another test with this whole
file makes ExUnit include the normally excluded `:remake_signed_in` case,
which rewrites the frozen fixture. Check that `test/fixtures/signed_in`
stays unchanged. Finish formatting before the test run so Mix keeps the
compiled protocol files available to the bundle tests.

## Playwright WebKit

Safari is WebKit, Chrome is not: scroll anchoring, `field-sizing`, and
IntersectionObserver timing differ. Playwright's WebKit is close to the
phone's.

```bash
PW=$(ls -d ~/.npm/_npx/*/node_modules/playwright-core | head -1)
node -e "const {webkit}=require('$PW'); …"
```

Keep scripts in `/tmp/pwtest/`. Reach a server from source at
`127.0.0.1:<port>`, not `localhost`: `Loopyard.PortLock` holds `[::1]` on
the same port and accepts without answering, so a request hangs. Sign in to the demo with a link (`server link`, in loopyard-ship), open an
agent, then drive and read: `page.evaluate(() => el.scrollTop)`, wait on real
signals (a stream item appearing), not sleeps.

On the app's Home route (`/` with a LoopyardShell user agent), the LiveView
wrapper can have zero height while its children are visible. Wait for
`[data-phx-main].phx-connected` with `{state: "attached"}`, then check
visibility on the actual card or section.

For Home, include a 768px window with the sidebar open. Inside the
remaining column, compare the reset time and each shortcut's scroll width
with its client width. The document can fit while a label is clipped.
Run previews that need an exact number of accounts in their own
`mix test` invocation, since other cases can leave test accounts in the
same server.

To reproduce a real thread (e.g. "older messages don't load"), copy that
agent's `log.jsonl` into a demo agent's folder, reproduce, then delete the
copy. Real logs never leave this machine.

## The iOS simulator

```bash
xcrun simctl list devices available | grep iPhone      # use a UDID; names drift
cd ~/Projects/loopyard/apps-split && xcodegen generate -q
xcodebuild -project Loopyard.xcodeproj -scheme Loopyard \
  -destination 'platform=iOS Simulator,id=<UDID>' -derivedDataPath /tmp/ly-sim-dd build
xcrun simctl boot <UDID>; xcrun simctl install <UDID> /tmp/ly-sim-dd/Build/Products/Debug-iphonesimulator/Loopyard.app
xcrun simctl launch <UDID> <bundle id> -serverAddress http://localhost:4143
xcrun simctl io <UDID> screenshot /tmp/sim.png                # then Read it
```

Simulator.app (the window) may not be installed: there is no tapping. To
drive the page, add a temporary Swift file that runs `Documents/drive.js` in
the web view on screen (find it by hit-testing the window's centre; several
web views are alive at once) and writes the answer to `drive.out`. Delete it
afterwards and never commit it.

The simulator does not show what the keyboard does to the page on a device.
Keyboard and scroll-view behaviour must be tried on a TestFlight build before
being called fixed (the native "document hold" passed on the simulator and
failed on the phone).

## From the record: what the server believed

An agent's whole life is `~/.loopyard2/agents/<id>/log.jsonl` (find the id by
`grep -l '"<name>"' ~/.loopyard2/agents/*/agent.json`). Each line is an entry:
`k` is `out` (from the harness, `m` the stream-json message), `in` (sent to it),
`taken`, `note`…, and `t` is when, in ms.

Replay it through the same reader the server uses to see what the screens were
told at any moment:

```elixir
# mix run --no-start /tmp/replay.exs
alias Loopyard.Inference.Reader
"~/.loopyard2/agents/<id>/log.jsonl" |> Path.expand() |> File.stream!()
|> Stream.map(&Jason.decode!/1)
|> Enum.reduce(%Reader{}, fn e, r ->
  {r, ops} = Reader.read(r, e)
  # e.g. count {:put, _} per minute (the spark), or Reader.going(r) at a time
  r
end)
```

Read what you see against the page's rules before calling it a bug: the spark
is ten one-minute bars drawn **newest on the left** (`UI.Graph.spark/1`), and
an agent whose turn is over with sub-agents or commands still going is at
work (`status_words/1`, the turn bar's `busy`).

## Testing a move to another machine

`test/support/moving.ex` has two machines in one VM, the second behind a
`CutProxy` that can be cut and mended. What a process prints goes out by the
first machine's link only, so an agent is never seen running on the second:
`up_there/2` says what its runner would. Agents' supervisor gives up at more
than three restarts in five seconds, so `restart/1` spaces them.

A stage is declared in `Loopyard.Moves.Stage` and changed through `stage/3`
in the agent's server. A test that finds one the declaration does not allow
raises. `LOOPYARD_WALKS=200 mix test test/loopyard/moves_walk_test.exs` makes
random moves; one that fails prints its `LOOPYARD_WALK_SEED`. With
`LOOPYARD_TIMES=1` it prints how long giving a move up takes.

What happens while something else is under way is tested by holding that
something, not by sleeping and hoping: `:sys.suspend(LoopyardRunner.Link)`
and the machine is asked but does not hear, `LoopyardRunner.Pack.placing/1`
held in a task and it cannot take a folder. Two that may not both win (Keep
it and the removal, a move back and the removal) each write down what they
do before they look at the other, and the test does the second in between.

`test/chaos/run` does the same with three real programs, and
`test/chaos/run pages` opens every state in WebKit with busy data and saves
the screenshots (`LOOPYARD_SHOTS`). Run `mix assets.build` first. An idle
agent is not started by a move: its folder on the old machine stays until it
gets a message there, and for a day after.

A machine that is behind comes in two kinds, and the chaos run builds both
from their commits: from before packs were listed (a move is refused), and
one that packs alike but cannot look at what a move leaves (the move goes,
the old folder stays). In one VM `Loopyard.Moving.before_lists/1` stands in
for the second. When what a pack looks like changes, name the new word in
the runner's `pack` service and move those commits on.

## A sheet that flashes and replaces the conversation

Check the rendered opener and the destination together. A link with
`data-shell="sheet"` must land on a page with `data-shell-present="sheet"`
on its first render. A declaration of `popover` ends a sheet flow and
Hyperkit loads that URL underneath. Test both ends of the link and keep a
normal way back on a picker that can be restored in the main window.

## Testing a harness switch

Use the isolated fixtures in `test/loopyard_web/codex_pages_test.exs` to
hold two chats, a task and the model sheet open over a restart and move.
Check the actual question link and menu with a CSS selector. A wire ID
prefixed with a raw process ID can contain dots and colons and break both.
For offline WebKit checks of a captured LiveView fragment, include the
root layout's UTF-8 charset, viewport and body classes, load the compiled
stylesheet and let entry transitions finish. Verify live actions with the
page tests separately.

For both directions in a live browser, build assets and run
`mix test --only harness_browser test/loopyard_web/harness_browser_test.exs`
with Playwright WebKit in `NODE_PATH`. Use a fresh `LOOPYARD_TEST_PORT`.
The browser check provisions two test devices. It uses the real runner
link and scripted provider executables. Set `HARNESS_SHOTS` to an existing
scratch directory for screenshots. Check the new controls in the other
viewer after an account change, since the account sheet dismisses itself.
A signed-in provider or device test still needs separate verification.

To check a late refusal, pick a command with arguments and change the
model in another viewer. Submit and start a different draft in the same
WebKit task. Reload before restoring each draft. Neither should have run.

For a tool warning, check the runner's connection report independently
of the action result. Codex ACP can emit a failed step with no output on
a declined permission or failed review while the helper remains connected.
Test a real disconnect immediately after that step. A local API fixture
can check the installed CLI and steering receipts, but cannot establish
the result of live inference or a provider's automatic review.

For a rehearsal with the installed clients, use the [handoff and approval prompts](../loopyard-provider/references/prompts.md#4-test-conversations).
Claude sign-in belongs to the Elixir app. A shell's `claude auth status` does
not describe Loopyard's accounts. In the isolated test home exercise
`Loopyard.SignIn.start/1` and the code exchange with a test executable.
Check that the resulting test credential reaches the installed Claude CLI.
A local endpoint should accept both streamed and ordinary responses.
Keep the key out of requests to real endpoints, logs and screenshots.
Identify this as a simulated response in the results. For real inference use
a separate authorized test account. Never borrow the owner's accounts.

Verify the request and the proposed action separately. An ACP client may
send arguments on an early tool frame and only an ID when asking for
permission. Check both viewers show the arguments and the right tool.
A single approval can select only an explicit one-time option. Decline
the test proposal itself and check that the agent sees that decision.

## Responsive lists and navigation

Include a 768–900px window with the sidebar open. Check both a list with
five facts and a tab row with a trailing action. Compare scrollWidth with
clientWidth on the document, navigation and list rows, then read the
labels. Ellipses can hide a broken layout without creating overflow.
When reusing one WebKit page across widths, let transitions settle after
each resize or disable them for the measurement pass.

## Two real runners and a link that misbehaves

`test/chaos/run [words of case names]` starts a throwaway mothership and
two runners as separate programs under `/private/tmp/lyc<port>` (port 5600
unless `LOOPYARD_CHAOS_PORT` says otherwise), with a proxy between each
runner and the machine link that can cut, stall, slow and corrupt. Use it
for anything that crosses machines. What it cost to learn:

- A fault only tests the middle of something if the thing is still in the
  middle. Check the step is live and bytes are passing before you cut, and
  make the payload larger than the kernel's socket buffers (tens of MB), or
  a killed runner's whole pack still arrives.
- `System.monotonic_time/1` is often below zero. "Never done yet" is a time
  in the past, not 0.
- `IO.binwrite/2` raises on a full disk; `:file.write/2` answers
  `{:error, :enospc}`.
- A function made in the script cannot be run on another node by `:rpc`:
  send text to `Code.eval_string/1`, or the check quietly finds nothing.
- The command line's `--join` needs https, which a test server has not: the
  script starts each runner as a joined one starts, with its own key.

## Alerts, on a simulator

- Point a private demo at a stand-in sender with the runtime's own flag, no
  setting needed: `ERL_AFLAGS="-loopyard gateway #{relay=>…,key=>…,shop=>…}"`,
  binaries written as numbers (`<<104,116,…>>`), since quotes are lost. The
  stand-in takes `POST /push` and hands the payload to `xcrun simctl push`.
- `simctl push` never runs LoopyardNotices and refuses a silent push. Have the
  stand-in open the box with Hyperkit's `SealedNotice.swift`, compiled on the
  Mac, with the key in the demo's `devices/<id>.json`, and push what it says.
  The extension itself and a withdrawal need a real phone.
- Press a banner with an XCUITest driver of its own (a small project whose
  test opens `ai.loopyard.app` and `com.apple.springboard`). Taps on the
  dimmed lock screen do nothing; a banner on the home screen takes them.
- If no app on the simulator is told its notification permission, see
  Hyperkit's extension skill (`dasd`).
- An app that adds an entitlement is tried as an update: sign in with the
  build on main, install the new one over it, and look for the sign-in in
  the simulator's keychain (`agrp` in `keychain-2-debug.db`).
