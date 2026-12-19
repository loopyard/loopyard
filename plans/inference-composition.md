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
- [x] Exercise process restart, model and account changes, failed startup, limits, and a process dying during handoff with fixture-backed tests.
- [x] Exercise two chats, an open model sheet, a task window and an approval across a provider change in LiveView tests. Render captured fragments at 390 and 1280 pixels in WebKit.
- [x] Verify a draft, an attachment and scroll position across both directions in the iPhone simulator with the real app, an isolated test server and scripted providers.
- [ ] Verify an authenticated Codex turn, child and approval on an isolated server, then a handoff with both providers authenticated.
- [x] Rehearse recovery on the packaged build, then integrate once the host has headroom and the approval connection is working.

## Harness composition

Each built-in harness has its own registration in `lib/loopyard/claude/harness.ex`
or `lib/loopyard/codex/harness.ex`. The registry indexes registrations.
`Inference.Harness.compose/2` combines the required launcher, credentials,
wire format and model catalog with optional components. Two components
cannot own the same setting. `Inference.Features` narrows the result for
the current session. The model picker, agent API and MCP actions use
the same model and effort choices.

| Feature | Claude Code | OpenAI via Codex ACP |
| --- | --- | --- |
| Mid-turn input | Stream input | Acknowledged steering when negotiated |
| Children | Local agents | ACP child sessions |
| Stop task | Local agents and local shell tasks | Children advertising cancellation |
| Background output | Validated task files | Streamed tool output only |
| Questions | Structured questions | Supported ACP forms |
| Native messages | Compatible Claude sessions on the same machine | No native recipient addressing registered |
| Peer messages | Loopyard `send_message`, approved by the person | Same |
| Permissions | Default, plan, accept edits | Live ACP mode choices |
| Planning | Permission mode | Collaboration mode when advertised |
| Speed | Fast with an eligible session and model | Only the tiers offered by the current model |
| Commands | Slash commands and skills | Slash commands and `$` skills |
| Plan updates | TodoWrite | ACP plan updates |
| Tool repair | Targeted MCP reconnect | Explicit reconnect of disconnected servers when available |
| Rewind | Fork compatible checkpoints, otherwise rebuild | Fork at an advertised end-of-turn cursor, otherwise rebuild |
| Cost | Reported session deltas | Estimate for priced models |
| Loopyard approvals | Manual or configured routine actions | Same rules, with MCP deadline |

The task adapter declares cancellation and background support. The task
itself must also be stoppable, current and owned by the active process.
Only a registered messaging adapter can classify a permission as a handoff.
A matching tool name on its own never enables the recipient picker.
A harness without questions receives a refusal so it can ask in chat.

Codex must advertise fork support and report a forkable end cursor for
the current root turn. A mid-turn steer has no independent boundary.
Missing or rejected checkpoints use Loopyard history. A fork that returns
the original session is rejected before any prompt can be sent.

The ACP translator dispatches to `Checkpoint`, `Tools`, `Plan`, `Prompt`, `Permission`,
`Settings`, `Usage`, `Children`, `Steering`, `Form` and `Image`. Keep ACP
payloads there. The server and screens consume the common conversation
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

## Adding a provider

Register a module in the build configuration under `:loopyard, :provider_modules`.
Implement the `Inference.Harness` behaviour and return
`Harness.compose(base, components)` from `registration/0`. Start with
the minimal fixture in `test/support/test_provider.ex`. Add components
only when the wire adapter can perform their operations.
The provider kind is the persisted account kind. The original Claude
accounts also accept the legacy nil kind. A credential adapter parses local
input and may implement a remote check. Account renewal verifies the kind
before writing credentials.

A provider without interactive login uses `sign_in: nil`. A provider that
offers sign-in supplies a page path and renewal handler. Keep its routes and
LiveView with its integration. Only those views listen to sign-in changes.
Completion, cancellation and code submission belong to the original
account target. Each built-in sign-in service still runs one flow at a time.

Installation is optional. Register installable programs in
`LoopyardRunner.Tools` and implement `LoopyardRunner.Tools.Installer`.
The machine page and install requests use the intersection of the server
providers and runner installers. The runner can operate independently of
the server.

`test/support/test_provider.ex` is registered only in test builds. It
answers offline over the runner link. The composition test checks its
chat, model sheet, history and handoff back to Claude. It also checks
isolation of sign-in windows and credentials.

## Live controls and delivery

`Inference.Controls`, `Commands`, `Plans` and `Recovery` each have a small
adapter contract. Register them independently. The session exposes the
intersection of the registration, the running process and the selected
model. The three model pickers use `LoopyardWeb.SessionControls`. Only an
expanded option creates menu rows. Provider-specific control values and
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
- With Claude Code and codex-acp installed, run `mix test --only harness_cli`
  after a CLI update. Both processes use disposable homes and dummy keys.
  The test checks the real model and command catalogs, then enters and
  leaves Plan through the session controls. It sends no model prompt.
- After `mix assets.build`, run `node test/commands.mjs`, `node test/keyboard.mjs`
  and `mix test --only harness_browser test/loopyard_web/harness_browser_test.exs`
  with Playwright WebKit and `NODE_PATH` set. The last check opens two
  test viewers and the account, model and settings pages. It uses the
  real runner link with scripted provider executables. It consumes no
  provider credentials.

## Completion criteria

A new provider can use the common lifecycle with only its supported integrations. A failed start leaves the conversation readable and retryable. Reconnecting to the same process restores its controls. A replacement never inherits the old process's authority. History, costs and attribution remain tied to the original work.
