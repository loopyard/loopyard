---
name: loopyard-provider
description: Add an inference provider, integrate a CLI or ACP harness, or change or review Claude Code and OpenAI Codex features in Loopyard. Use for account credentials, launch, capability negotiation, steering, tasks, approvals, artifacts, pricing, cross-provider handoff and regression checks.
---

# Working on an inference provider

Start in an isolated server worktree. Read `AGENTS.md`, [the feature matrix](../../../plans/inference-composition.md) and the tests for the behavior you are changing. Use [the prompt collection](references/prompts.md) for a new provider, a parity audit or a release rehearsal. Follow `flow-walk` for account flows, the chat and UI skills for screens, `loopyard-verify` for evidence and `loopyard-ship` for release.

## Establish what the provider actually supports

Identify the CLI, version, protocol, identity and account type. Compare its handshake, a model-specific change and one completed turn with the installed adapters. Keep only synthetic, redacted examples. Record the source of each claim in the matrix. Distinguish provider support, session availability and the active model's choices. A plan update alone proves neither a running child nor cancellation.

Use `test/support/test_provider.ex` and `config/test.exs` to start with a headless provider. Get one turn through the real runner, durable log, agent, chat and history with no optional controls. Then add one supported capability at a time. For a change to either existing provider, reproduce it at its boundary first.

## Register an adapter

1. Implement `Loopyard.Inference.Harness.registration/0` with `Harness.compose(base, components)`. Supply a stable string `kind`, human `name`, `maker` and `cli`, and modules for `credentials`, `launch` and `wire`. Optional `icon` names a sign of our own in `UI.Display.line_icon`, shown as a small tile by `UI.Home.provider_mark`. Never use a maker's logo: OpenAI, Anthropic and Google all want permission first. The registry derives the stored account kind. See `lib/loopyard/{claude,codex}/harness.ex`. Keep old recordings readable. Only historical Claude accounts use the nil account kind.
2. Register the module in `config :loopyard, provider_modules: [...]` at compile time. The registry appends this list to Claude and Codex. Keep the test fixture in the test list. Keep experimental providers in test builds until they have a working account and launch path. Recompile when the list changes. Check for conflicting kinds, historical names and components.
3. Let the Elixir app own each credential. Implement `Inference.Credentials.parse/1` and optionally `check/1`. Use `Accounts.connect/3` and `reconnect/3`. For a CLI exchange use `Inference.SignInCLI.open/4` with the provider’s config variable. Retain its port and private home until `SignInCLI.stop/1`. Match installer PID, port and timer reference before processing results. Never log CLI fragments. Add sensitive field names to the Phoenix parameter filter and prove redaction with `Phoenix.Logger.filter_values/1`. Scope code submission, cancellation and completion to the original account and provider. A headless registration leaves `sign_in` nil. For interactive setup add a route, page, renewal handler, and a `sign_in` descriptor like the built-ins. Test two windows, split output, expiry, cancellation during install and failed renewal. Delay an old timer past a retry. Test the installed client with no personal credentials. Keep credentials out of logs, chat, URLs, test artifacts and command arguments.
4. Implement `Inference.Launcher.launch/6` and `current_version/1`. Give the runner an explicit working folder and per-account credential scope. Use `Inference.Context.brief/3` for shared instructions, including only tools available to this session. Provide a small provider-specific instruction for displaying an image. Preserve `Inference.Handoff` semantics on resume, drain and rebuild. Register installation separately through `LoopyardRunner.Tools.Installer` when needed, and name that tool in the registration's `install` key: the runner then installs a missing CLI as an agent starts (`installing`); the mothership looks for its newest release daily (implement `release/0`, needing nothing installed on the server; `latest/0` for an older mothership's machines) and names one version for every machine (`Loopyard.AgentVersions.fleet/1`, `Loopyard.Harnesses`), which runners fetch with your `install/2`; a version that fails to start is held back for every machine; the Machines page lists it. Test with a fake installer (`test/support/fake_installer.ex`, the runner's `:tools` env), never a real one.
5. Implement `Inference.Wire` or reuse `Inference.StreamJSON`. Translate distinct protocols at the runner boundary. Normalize input, output, errors, partial UTF-8 lines, tool calls, terminal outcomes and cancellation. Handle retries with the same encoder. Scope every request to the process that owns it.

## Compose optional features

Choose the smallest matching integration under `lib/loopyard/inference/`. Inspect behavior callbacks and both built-ins before creating another abstraction.

| Capability | Implementation and negative case |
| --- | --- |
| Catalog | Compose `Harness.catalog(MyProvider.Catalog)` for provider-specific `fallback/0`, `preferred?/1` and `name/1`. Return `nil` for unfamiliar IDs. A static provider can supply `models` on the base instead. Omit both for a dynamic-only provider. Check a live name without a description, an account switch and a stale creation form. |
| Effort, speed and planning | `Capabilities`, `Features`, `Controls` and `Session` narrow choices using live reports. Withdraw old choices on model change. Test stale taps in the model sheet, settings and chat. |
| Commands and skills | `Commands` owns the catalog. Bind selection to the session. Preserve arguments, later drafts and attachments after rejection. |
| Steering | Use `Delivery.Stream` for concurrent input or `Delivery.Acknowledged` for per-message receipts. Explicit refusal queues once. An unknown outcome cannot be retried automatically. |
| Plans and children | `Plans` holds checklists. `Tasks` scopes child text, progress, cancellation, questions and results. Test interleaved IDs and a child that outlives its parent. |
| Permissions and questions | Start with `Approvals.Manual`. Bind decisions to the original request, child and generation. A one-time reply cannot authorize a lasting permission. Cancel unsupported or secret forms. |
| Peer messages | Use `agent_messages` for proposals approved by a person. Files ride as `attachments`: the sender's MCP helper reads them (`LoopyardRunner.Enclosures`: working folder, own files folder, staging folder; links resolved, hidden names refused), the server keeps them with the sender's artifacts for the approval card and fits them for the recipient as a person's (`Attachments.fit/3`). Never a path in the text. Native recipient routing needs a separate `Messaging` adapter. |
| Usage | `Usage` counts a turn once and keeps child attribution separate. Prefer reported charges. Use `Pricing` for an estimate with a known model and rate. Keep unknown cost distinct from zero. |
| Rewind and recovery | Default to rebuilding from history. Fork only supported checkpoints. `Recovery` must distinguish a safe targeted repair from one needing sign-in. |
| Diagnostics | Register `IntegrationHealth` observers for actual outcomes. Emit safe failure and recovery events once per transition. Never report credentials, arguments, file paths or output. |

The session snapshot drives every viewer and server-side validation. Reconcile on capability withdrawal, stop, crash, move and reconnect. Preserve history but discard obsolete authority. Keep provider branches out of shared chat and the agent server. Use the image server, width variants and a single keyed preview per artifact. Never point a phone at an agent's local filesystem.

## Shared settings and permissions

`Loopyard.AgentSettings` keeps one record per kind (never ask, always ask, refuse, `pass`). Never ask is decided on the mothership when the permission request arrives (`Agents.Server.settled/2`, live only, answer tagged `"ly" => "settings"` so replay shows the same). The shell is read by `AgentSettings.Shell`, which refuses anything it cannot prove. Always ask and refuse are decided there too and also go to Claude Code as `--settings` `ask`/`deny` rules. Claude Code gets `pass` merged into `--settings`; Codex gets it as `CODEX_CONFIG`, which the bridge merges with its tools. Codex has no launch-time command rules, because execpolicy reads only `.rules` files. Its always-ask and refuse rules therefore apply only to what Codex itself asks about.

How Claude Code 2.1.346 matches rules. This was probed with a fake Messages API (`ANTHROPIC_BASE_URL` to a local stub that returns one Bash `tool_use`, a throwaway `CLAUDE_CONFIG_DIR` and `HOME`, and `--permission-prompt-tool stdio`). No account was used:
- `ls`, `stat` and `cat` of a path outside the working folder ask, even with `Bash(ls:*)` allowed by `--settings`. A path check runs after the rule. `du` and `uname` run, and `sw_vers` asks.
- `Read(//**)` in allow lets its built-in read-only commands run anywhere, but it also opens the Read tool everywhere and still asks for `sw_vers`. It is not used.
- These all ask (`subcommandResults` or `other`) even when the first word is allowed: compound commands, pipes into `tee`, `> file`, `$(...)`, backticks, `git -c`, `FOO=1 ls`, `find -delete` and `find -exec`.
- An `ask` rule from `--settings` (`flagSettings`) asks even when the machine's user file allows the command. A `deny` rule refuses without asking. `Bash(npm publish:*)` matches the command with and without arguments.
- A `can_use_tool` request carries `decision_reason_type` (`rule`, `subcommandResults`, `other`, `safetyCheck`). The shared settings never answer `safetyCheck`.

## When a harness version fails

Going back from a version is one mechanism for every harness (`Loopyard.AgentVersions`, `did_not_work/4` in the agent server; the failure table is in `docs/loopyard-v2.md`). A new harness keeps it by: answering the first request only once really up; ending 77 when it cannot sign in and 69 (`Tools.unavailable/0`) when its program cannot be had; saying "Running PROGRAM VERSION." first on stderr. Tests stage each way with stand-ins (`test/support/fake_claude_*`, `fake_codex_*`; a codex-acp bridge with its own tools folder in `agent_versions_test.exs`). Traps: `function_exported?/3` is false for a module not yet loaded (`Code.ensure_loaded?` first); an `elixir` bridge given its own `PATH` still needs `erl` on it; tests must set `:tools_dir` and `:claude_versions_dir` (both configs do) or they write into the real `~/.local/share`.

## When a machine is updated under its agents

A machine brought up to date holds its agents still first (`Loopyard.Updates`, `Loopyard.Updates.Machine`, and per agent the pure `Loopyard.Agents.Pause`, whose effects the agent server carries out; the record is in `docs/loopyard-v2.md`, "Update all machines", the real run in `docs/testing-machine-links.md`, I). A new harness keeps it by: answering an interrupt by closing the turn; resuming its session on a fresh process; and having a version command the runner can ask (`runs?/1` on its installer), which is the proof that a named version is not only on disk. What each of these cost to find:

- A version being there says nothing of whether it runs, and what a runner said of the version before says nothing of this one: the proof waits for the runner's word on this version (`"runs"` in its tools report names every program it can ask, with nothing under it until asked).
- A process started for the pick up can end before it is up. The hold must end with it, or the agent says "Updating" until the pick up times out.
- An agent waiting on a person is never paused: its process, request and card stay. A machine whose runner must stop while such an answer would be cut is passed over.
- Only an agent whose version changes, or whose process no keeper would carry, is stopped (`Updates.Machine.plan/1`). A harness needs nothing for this beyond being started under a keeper.
- What is cut in the background is told to the agent as it is picked up. A harness that can have a sub-agent go on implements `resume/1` of `Loopyard.Inference.Tasks` (what to call, with which id); one that cannot leaves it out.
- A kernel does nothing when told to switch now to a bundle it has not fetched. Offer first, then tell (`KernelLink.now/1`).
- The coordinator is the last child of the supervisor. Under `rest_for_one`, a crash in it anywhere earlier restarts the endpoint.

The real CLIs run under Loopyard with no account against `test/support/fake_inference_api.py` (the procedure is `docs/testing-machine-links.md`, J). What it took: Claude Code gets the API's address from `.claude/settings.json` in a scratch `HOME` (the child's environment does not carry it) and needs `ENABLE_TOOL_SEARCH=false` there, or MCP tools are not in the request; Codex takes `openai_base_url` from `config.toml` in its home under the runner's folder, calls MCP tools from JavaScript handed to its `exec` tool, and first asks a model to review each call. An agent's tools (`runner mcp`) hold one registration with the runner for vitals and find a new runner by themselves; each call is a socket of its own, so the tools can answer while the registration is missing: `tools_connected` is the registration, not the calls.

## Prove the result

Run [the verification checklist](../../../plans/inference-composition.md#regression-checks) from this worktree. Start with the registry and headless provider, then the adapters, then a real runner and two viewers. Use a fresh test home on an unused port. Never redeem a live owner link, read production credentials or browse the live service for a test.

Write down which responses were scripted, which binaries were installed, which accounts answered real prompts and which devices were used. A CLI handshake proves the catalog. A successful one-way reply proves only that direction. Check both moves, one supported same-process change, a stale permission, a lost connection, rollback and retained history. Record the tested build, limits and any gaps in the issue and design record.

## An agent behind the ACP bridge

ACP is where it starts, not the most it does. Give it a harness in the runner beside the one on the server: `LoopyardRunner.Acp.<Agent>` with `Harness.compose/2`, its parts in `runner/lib/loopyard_runner/acp/<agent>/` (see `codex.ex`, `antigravity.ex`). Never write `if` the agent in `Translate`, `Tools` or `Form`: what is only its own is a part, and `Acp.Steps` can take any event over whole. The table in `plans/inference-composition.md` says what each does; add a column.

Find out what it does by recording it, not from its documentation. The real CLI against a stand-in for its API that makes the tool call a message names, each ability once, and then the pairs that meet: a message during a permission, during a command, during a sub-agent; Stop with something in the background; a command that outlives its turn; a tool that waits longer than the CLI's own limit. Keep each recording as a fixture and play it through the bridge (`runner/test/antigravity_abilities_test.exs`).

What Antigravity taught: a second prompt answers the first at once, sometimes with tokens (add them up); tools handed to a session are cut off after three minutes unless its own config file names them, and that file is shared by the account's agents, so whose tools they are goes in the environment; servers in that file are not waited for, so a first message can find no tools, and the session is also given a small entry of the same name that ends when the tools have been listed (`runner mcp --ready FILE`); words said after a daemon ends have no result and no usage; texts in one prompt are put together with nothing between them, so the media part keeps them apart; a command that exits with an error is "completed".

Signing in with a Google account is `agy acp --login` (`Loopyard.GeminiSignIn`): it prints an address, reads a code or the address of the page it ended on from plain stdin, and exits 1 on a bad one. It would keep the sign-in in the Mac's keychain, one for the whole machine, so it always runs with `AGY_CLI_FORCE_FILE_TOKEN_STORAGE=true` and a `--gemini-dir` of the account's own; the file goes with each start and is left alone on a node once there, as the CLI refreshes it in place. Never send `authenticate` for it: with a sign-in that no longer works that opens a browser on the node. Loopyard never calls Google with it (their terms). The walk with a made-up code is in `test/gemini.mjs`.

An agent's session moves with it only if `LoopyardRunner.Pack.session/1` knows where the CLI keeps it.
