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
- [ ] Verify a real authenticated Codex turn, child and approval on an isolated server. Verify moving between real providers with drafts, attachments and scrolling intact in the native app.
- [x] Rehearse recovery on the packaged build, then integrate once the host has headroom and the approval connection is working.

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
Its `registration/0` supplies the launcher, credentials, wire codec, task and
approval adapters, initial choices, usage units and supported features.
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
behavior until replaced. This detects exits after registration. It cannot
detect a hung helper, a missing initial registration or a browser failing
to display a stored artifact.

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

## Completion criteria

A new provider can use the common lifecycle with only its supported integrations. A failed start leaves the conversation readable and retryable. Reconnecting to the same process restores its controls. A replacement never inherits the old process's authority. History, costs and attribution remain tied to the original work.
