# Composable inference sessions

Keep one Loopyard agent, its conversation, files, drafts and links intact as the person changes accounts, models or providers. A person reading a Claude task should still be able to inspect it after switching to OpenAI. A pending approval from Claude must never authorize a Codex action.

This follows #90 and #3. It covers how the running agent and its screens adapt as integrations come and go. Related work includes native features (#8), live model choices (#91), browser tests (#92), skills (#94) and sub-agent attribution (#96).

## Architecture

Loopyard owns the durable record. A provider supplies a launch adapter and optional integrations. Compose the effective set from adapter support, negotiated session features and the active model. Share implementations where semantics match. Allow provider-specific actions and views. An absent integration contributes no live controls. Keep historical renderers available independently.

Use the existing agent ID and process incarnation as the generation. Scope requests, child sessions, subscriptions, timers and replies to their owner. Check ownership on the server even when a stale browser still shows the old button. Reconcile feature changes within a generation when a model changes.

## Delivery checklist

- [x] Extract provider launch and session policy. Separate handoff prompts from Claude. Clear incompatible model, effort and context on moves, including replay.
- [x] Bind browser settings, approvals, tasks and proposals to their owner. Reject stale actions during a handoff. Preserve pending responses when reconnecting to the same process.
- [x] Share the capability snapshot across the conversation, model sheet and task window. Check ownership again before polling for task output or cancelling a child.
- [x] Keep plans distinct from running work. Translate ACP child sessions into task history, including nested and parallel children, streamed messages, approvals, completion, failure, cancellation and reported usage.
- [x] Keep Claude background commands and mid-turn steering. Negotiate Codex steering and keep declined inputs in the durable queue. Support ACP string questions and per-child cancellation when advertised.
- [x] Confirm a signed-in Codex session accepts two mid-turn corrections in order. The live run returned both receipts after 188 ms and a single result containing the corrected answer. That run exposed joined progress and answer text. Recorded ACP and scripted chat tests verify the fix across reload.
- [x] Exercise process restart, model and account changes, failed startup, limits, and a process dying during handoff with fixture-backed tests.
- [x] Exercise two chats, an open model sheet, a task window and an approval across a provider change in LiveView tests. Render captured fragments at 390 and 1280 pixels in WebKit.
- [x] Verify a draft, an attachment and scroll position across both directions in the iPhone simulator with the real app, an isolated test server and scripted providers.
- [x] Use a signed-in Codex client on an isolated server. Start a native child, observe the child result, permit the synthetic confirmation tool once and decline its proposal. Verify the parent receives the outcome (#138).
- [x] Move Claude → Codex → Claude in two WebKit viewers, retaining an unsent file, draft and reading position. Verify two session words and an in-place Codex model change. The installed Claude client used a local API fixture and a test account renewed through the Elixir app. Codex answered live (#92).
- [ ] Repeat with both providers connected to their own live test accounts. Verify on a physical iPhone as well as the simulator.
- [x] Rehearse recovery on the packaged build, then integrate once the host has headroom and the approval connection is working.

## Harness composition

Each built-in harness has its own registration in `lib/loopyard/claude/harness.ex`
or `lib/loopyard/codex/harness.ex`. The registry indexes registrations.
`Inference.Harness.compose/2` combines the required launcher, credentials,
and wire format with optional components. Two components
cannot own the same setting. `Inference.Features` narrows the result for
the current session. The model picker, agent API and MCP actions use
the same model and effort choices.

| Feature | Claude Code | OpenAI via Codex ACP | Gemini via Antigravity ACP |
| --- | --- | --- | --- |
| Mid-turn input | Stream input | Acknowledged steering when negotiated | A second prompt joins the turn; it waits while a permission or question is open |
| Children | Local agents | ACP child sessions | Sub-agents by name and task; the CLI does not send what they say |
| Stop task | Local agents and local shell tasks | Children advertising cancellation | None of its own: Stop ends the turn and all of them |
| Background | Commands, with validated task files | Streamed tool output only | Commands, workflows and timers; a daemon outlives the turn |
| Questions | Structured questions | Supported ACP forms | Forms, with several choices and an answer in one's own words |
| Native messages | Compatible Claude sessions on the same machine | No native recipient addressing registered | None |
| Peer messages | Loopyard `send_message`, approved by the person; files go as attachments, carried as bytes and delivered like a person's | Same | Same |
| Permissions | Default, plan, accept edits | Live ACP mode choices | Default, plan, accept edits |
| Planning | Permission mode | Collaboration mode when advertised | Permission mode |
| Speed | Fast with an eligible session and model | Only the tiers offered by the current model | None |
| Commands | Slash commands and skills | Slash commands and `$` skills | Slash commands |
| Plan updates | TodoWrite | ACP plan updates | Its `update_steps` tool |
| Files in a message | Pictures, PDFs, text | Pictures; others by path | Pictures, PDFs, text |
| Pictures it reads | Tool results | `view_image` | `read_file` of a picture |
| Tool repair | Targeted MCP reconnect | Explicit reconnect of disconnected servers when available | None |
| Rewind | Fork compatible checkpoints, otherwise rebuild | Fork at an advertised end-of-turn cursor, otherwise rebuild | Rebuild: its fork is only of the whole conversation |
| Session in a move | Its file and its sub-agents' | Its file | Its files and its sub-agents' |
| Cost | Reported session deltas | Estimate for priced models | Estimate for priced models |
| Loopyard approvals | Manual or configured routine actions | Same rules, with MCP deadline | Same rules, no deadline |

The task adapter declares cancellation and background support. The task
itself must also be stoppable, current and owned by the active process.
Only a registered messaging adapter can classify a permission as a handoff.
A matching tool name on its own never enables the recipient picker.
A harness without questions receives a refusal so it can ask in chat.

Codex must advertise fork support and report a forkable end cursor for
the current root turn. A mid-turn steer has no independent boundary.
Missing or rejected checkpoints use Loopyard history. A fork that returns
the original session is rejected before any prompt can be sent.

The runner's ACP bridge is composed the same way. `LoopyardRunner.Acp.Harness.compose/2`
makes a harness of parts: launch, sign-in, opening, options, steering, steps,
questions, checkpoints, limits, tokens, failures and media. `Acp.Codex` and
`Acp.Antigravity` each compose theirs, from modules in a folder of their own.
`Acp.Translate` keeps the session, its order, turns and requests, asks the
parts, and never asks which agent it is. What several agents share is in
`Tools`, `Plan`, `Prompt`, `Permission`, `Settings`, `Usage`, `Children`, `Form`
and `Image`.

The parts are not the least that all agents have in common. A part has the
bridge's state in its hands. `steps` is a list, asked in order before
anything shared: one of them can take over an event whole, draw a tool as
what it is, start and end tasks, or begin a turn no prompt began. An ability
only one agent has is a module only its harness names.

Keep ACP payloads there. The server and screens consume the common conversation
format. On model changes, clear the previous reasoning level until the
new model supplies applicable choices.

## Integration boundaries

The registry in `Inference.Providers` supplies initial choices, launchers and
optional features. Each entry selects a wire codec, approval policy, task
adapter and health observers. `Inference.Session` resolves a single set of
controls for the UI and the server. The model and handshake can remove
controls. Neither can add one the provider did not register. Removing task
support also removes cancellation and background output.

`Inference.Wire` maps semantic requests and encodes every write, including
retries. `Inference.Capabilities` normalizes model and context reports.
`Inference.Approvals` builds cards and validates replies. Internal routing
is specific to Claude. Unknown recorded providers always require a person
and have no task adapter. `Inference.Tasks` owns lifetimes while adapters
interpret task output and cancellation. `Inference.Usage` folds reported
costs and tokens once per turn.

`Inference.Context` builds the instructions shared across
harnesses. `Inference.Protocol` and `Inference.Reader` own the conversation
format. A harness that speaks another protocol can translate at the runner
boundary. Keep its sign-in, install and launch code with the adapter.

Claude Code reports background commands. The current Codex ACP bridge
uses protocol v1 and does not advertise terminal hosting. The bridge forwards
the adapter’s steering capability. A model may narrow it. Tagged user messages
use `_session/steering` with `promptRequired` so only Loopyard can start
the fallback turn. Receipts survive replay. An ambiguous delivery shows
a warning and does not retry automatically. It tracks command
tool calls and child sessions separately. A child can outlive the parent
turn. Per-task token totals use reported usage and never add a second charge
to the account. Unsupported or secret forms are cancelled.

The ACP bridge keeps one `Acp.Messages` state per root or child stream.
An ACP `messageId` identifies adjacent chunks of the same message.
A changed ID or a transition between text and thought finishes the
previous message before the next delta. A locally generated ID connects
the live text to its durable frame. Older senders without IDs can still
use contiguous chunks. Keep progress separate from the final answer
even when there are no tools or turn boundaries between them.

## Adding a provider

Start with the [provider skill](../.claude/skills/loopyard-provider/SKILL.md)
and [test prompts](../.claude/skills/loopyard-provider/references/prompts.md).
Register a module in the build configuration under `:loopyard, :provider_modules`.
This extends both built-ins. The registry rejects duplicate kinds, historical
names, sign-in routes, model IDs within a catalog and conflicting integrations.
Implement the `Inference.Harness` behaviour and return
`Harness.compose(base, components)` from `registration/0`. Start with
the minimal fixture in `test/support/test_provider.ex`. Add components
only when the wire adapter can perform their operations.
The provider kind is the persisted account kind. The original Claude
accounts also accept the legacy nil kind. A credential adapter parses local
input and may implement a remote check. Account renewal verifies the kind
before writing credentials.

The optional `Harness.catalog/1` component owns initial choices, preferred
models and labels for historical IDs. A provider can supply plain fallback
models or defer all choices to its launcher. A live catalog is scoped to
the selected account. Ignore default placeholders, duplicate IDs and a
draining session. A name without a description is still a valid choice.
Recheck the choice when submitting the form. Never infer compatibility
from another provider's model names.

A provider without interactive login uses `sign_in: nil`. A provider that
offers sign-in supplies a page path and renewal handler. Keep its routes and
LiveView with its integration. Only those views listen to sign-in changes.
Completion, cancellation and code submission belong to the original
account target. Each built-in sign-in service still runs one flow at a time.

A user connects Claude under **Inference → Add an account → Claude**.
`Loopyard.SignIn` runs `claude setup-token` on the server.
The user authorizes it in their browser and returns the code to the app.
`Accounts` stores the resulting token, which the launcher passes to the
selected agent as `CLAUDE_CODE_OAUTH_TOKEN`. No separate Mac login is
needed.

For **Inference → Add an account → Codex**, `Loopyard.CodexSignIn` runs
`codex login --device-auth`. If the code is blocked, check the personal
security setting or the workspace permission in [OpenAI’s authentication
guide](https://learn.chatgpt.com/docs/auth). The page also accepts an
OpenAI API key. The account selected in Loopyard determines the credential
used for each launch. Codex has 30 seconds to show the complete device
code. The fifteen-minute approval timer begins when it arrives.

`Inference.SignInCLI` runs the command in a new private directory with
a filtered environment. It keeps the CLI's configuration separate from
the person's shell login. Both providers can install a missing CLI on
the server machine. A late installer result, port or timeout belongs to
its original attempt. Stop and clean up on cancellation, failure or
completion. Log the phase only. Arbitrary output fragments may contain
portions of an authorization code or token.

Installation is optional. Register installable programs in
`LoopyardRunner.Tools` and implement `LoopyardRunner.Tools.Installer`,
then name the tool in the harness registration (`install: "kind"`). The
machine page lists, installs and updates (Install / Update) exactly the
providers whose registration names a tool the runner has. An agent
started on a machine without its CLI is not refused: that machine's
runner installs it with the tool's installer first, says `installing`
over the link (the agent page shows "Installing <CLI>" and a note), holds
queued input, and starts the agent when it is there
(`LoopyardRunner.Proc`). The runner can operate independently of the
server. Loopyard owns every piece: agents run the newest version in
Loopyard's tools folder that has not failed on that machine, the
PATH's only when nothing could be fetched. Once a day, as an agent
starts, `LoopyardRunner.Tools.roll_forward/2` refreshes the piece's
runtime (`refresh/1`, Codex's own Node) and fetches its newest release
(`latest/0`, checksummed for Claude Code) beside the others; running
agents keep theirs and the next start rolls forward, with the models the
new version lists. A version that ends before it shows it works (the
start, an exit before its first turn, a hung handshake;
`AgentVersions.cause/2` keeps account and fetch failures out) is marked
bad on that machine (`bad_version`), and the agent starts once more on
the newest older version that has worked; if that fails too, the mark
is taken back. The machine page shows the version in use, a fallback,
and when it last looked. Only the CLI an agent
needs is installed, only when it is missing or a person asks: no package
managers, profile edits or other machine management.

`test/support/test_provider.ex` is registered only in test builds. It
answers offline over the runner link. The composition test checks its
chat, model sheet, history and handoff back to Claude. It also checks
isolation of sign-in windows and credentials.

## Live controls and delivery

`Inference.Controls`, `Commands`, `Plans` and `Recovery` each have a small
adapter contract. Register them independently. The session exposes the
intersection of the registration, the running process and the selected
model. The composer keeps the model and effort in one short label. Its
popover and native sheet share `LoopyardWeb.Models.model_picker/1`. They
show current values first, with a separate Account row when there is a
choice. The inspector already has an account row of its own. Opening a
field shows just that list. Even an idle move must notify every viewer
because the account and session token can change without a status change.

All three pickers use `LoopyardWeb.SessionControls`. Only the expanded
session option creates menu rows. Provider-specific control values and
commands stay on that instance of the CLI. The session signature covers
the live catalog, current settings and pending changes. Check it again at
submission, including a restored draft and a tap from a second viewer.

The command picker fetches six filtered entries at a time. A new snapshot
can withdraw any command, including the entire catalog. Picking a command
with arguments edits the draft. A selection without arguments can submit
directly. A command gets its own numbered input and the usual browser
stamp. Never replay it as a person’s message to a different process.

The plan integration keeps one checklist for each active turn and child.
Only an accepted update replaces it. The task view shows its child's text,
steps and plan. Chat keeps the parent, permissions, questions, failures
and artifacts. Filter before applying history limits so a verbose child
cannot displace the parent's answer.

`Inference.AgentMessages` checks both registrations and takes a snapshot
of the recipient before the person sees the proposal. Approval applies to
that exact target and text. Delivery runs outside both agent mailboxes,
is stamped and waits for the recipient to store or queue it. The sender
records a pending receipt before dispatch. When a receipt is missing
after a restart, report uncertainty and leave retry to the person.

## Runtime integration health

Each provider selects observers in `Inference.Providers`. The bridge owns
wire details and labels results that promise an image. The reader supplies
a completed step after artifact storage. Observers implement
`Inference.IntegrationHealth.observe/1` and return `:skip`, `:ok`, or
`{:error, safe_message}`. Keep tool arguments, paths and output out of
warnings and telemetry.

A first observed failure writes a chat note. A successful observation
of that integration clears suppression. Starting a new process clears
all checks. Replay shows recorded notes without re-emitting telemetry.
The server emits `[:loopyard, :inference, :integration]` on failure and
recovery. A new MCP helper registers a lifetime socket with the runner.
The runner checks process ownership and reports loss of the last helper
after a three-second grace period via normal vitals. No inference call
or polling loop is needed. A moving or replaced process cannot report
against its successor. Older runners and helpers keep their existing
behavior until replaced.

A missed process sample leaves CPU unknown until two valid samples are
available. Ignore impossible CPU totals from older runners.
`LoopyardRunner.OS.Probe` gives a process-tree lookup 1.5 seconds,
a CPU sample five seconds and a folder scan two seconds. Each worker
discards partial output and stops its own command on expiry. A failed
lookup cannot establish tool ownership or prove that an agent died.

The current runner also allows one minute after first output for expected
tools to register. A helper retries a broken lifetime connection. It can
retry a missing local listener before sending a call. After sending, only
the same numbered request may resume. Read-only lookups have bounded
waits. Approvals keep their own deadlines. A closed socket alone cannot
authorize an action.

Periodic process-tree checks share a snapshot across agents. A separate
live port and fresh OS check authenticate each caller. A failed sample
cannot prove that a process died. A lost connection can trigger a single
non-interactive, targeted repair when the session is safe. A broader
repair that can ask for sign-in requires the person's action. A successful
control response alone does not prove that the connection is back.

Agent settings show the version, connection, steering and available
features. Unanswered initialization and setting requests emit
`[:loopyard, :inference, :timeout]`. A long quiet turn by itself never
triggers an interrupt. The checks cannot prove a browser displayed a
stored image or detect every hung child.

## Regression checks

- `test/loopyard/provider_contract_test.exs` exercises provider isolation,
  feature removal and request encoding. `runner/test/ports_test.exs` covers
  socket ownership, overlapping helpers, loss and recovery.
- `runner/test/acp_sessions_test.exs` covers interleaved child IDs, replayed
  notifications, cancellation, child usage and form routing.
- `test/loopyard_web/codex_pages_test.exs` runs the real bridge with scripted
  provider frames. The handoff test restarts the agent server while a child
  is waiting, then causes the old harness to exit during a drain.
- `test/loopyard/inference_session_test.exs` includes a minimal launcher and
  reused wire IDs. `test/loopyard_web/actions_test.exs` checks reused proposal
  references.

- `test/loopyard/approval_transport_test.exs` follows an actual stdio helper through the ACP bridge, OS ownership check and runner link. It verifies that a pending approval leaves unrelated tools responsive.
- `test/loopyard/harness_features_test.exs` checks capability withdrawal,
  permission and speed changes, scoped commands, receipts and long tasks.
- `test/loopyard/sign_in_cli_test.exs` covers isolated sign-in, a split
  device code, cancellation, retries, stale events and cleanup.
  For the installed clients use `mix test --only claude_cli test/loopyard/sign_in_contract_test.exs`
  and `mix test --only codex_cli test/loopyard/codex_sign_in_contract_test.exs`.
  These two opt-in checks contact the providers. They exercise a rejected
  Claude code and cancel an unredeemed OpenAI code. Neither needs an
  account token. Keep them separate from the paid account check.
- With Claude Code and codex-acp installed, run `mix test --only harness_cli`
  after a CLI update. Both processes use disposable homes and dummy keys.
  The test checks the real model and command catalogs, then enters and
  leaves Plan through the session controls. It sends no model prompt.
- After `mix assets.build`, run `node test/commands.mjs`, `node test/keyboard.mjs`
  and `mix test --only harness_browser test/loopyard_web/harness_browser_test.exs`
  with Playwright WebKit and `NODE_PATH` set. The last check opens two
  test viewers and the account, model and settings pages. It switches
  accounts from the composer with an unsent draft and attachment, checks
  dismissal and reopening, then switches back from the account sheet. It also checks
  provider marks, account selection, the new-agent catalog and a one-time
  MCP request whose arguments arrived in an earlier frame. It uses the
  real runner link with scripted provider executables. It consumes no
  provider credentials.

## Completion criteria

A new provider can use the common lifecycle with only its supported integrations. A failed start leaves the conversation readable and retryable. Reconnecting to the same process restores its controls. A replacement never inherits the old process's authority. History, costs and attribution remain tied to the original work.
