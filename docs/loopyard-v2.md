# Loopyard 2

The one place for what Loopyard 2 is, why it is built this way, what has been
measured, and what to do next. Read this first, then check the code and tests it
links to. Update it in the same change as anything that makes it untrue.

Last updated: 2026-12-01.

## What it is for

One person, several Claude subscription accounts, one Mac (later more machines).
Today, changing account means signing out and in on every device, and a
conversation that runs out of quota is stuck with the account it started on.

Loopyard 2 fixes that:

- Add each Claude account once.
- Start agents (real Claude Code, with its sub-agents, skills and models) in any
  folder, each on a chosen account, several at the same time.
- Talk to them from a phone or a desktop browser. See screenshots of what they
  built in the conversation.
- When an account runs low, move the agent to another account. The conversation,
  the folder and the organisation stay as they are.

Loopyard is the controller and the chat. Claude Code does the work. It is not a
new coding harness, an inference gateway, a remote desktop or a provisioning
system.

Done means the owner uses it for ordinary development in place of Claude
Desktop, and the five evals below pass on real machines.

## Where it stands

It runs. On this Mac, with one real account, real Claude Code was driven from a
phone-width browser: it answered, drew an image that showed inline in the chat,
asked a two-part question that was answered from a card, kept working through a
restart of the mothership, and was moved to another account in the middle of a
task and back again. Sixty-four automated tests cover the same paths.

It is not yet in daily use. Not done: a second real account, a real phone, the
iOS and macOS screenshot evals, a second machine, running as a service. See
[Evals](#evals) and [Known gaps](#known-gaps) for exactly what was and was not
shown.

## The model

```
 phone / desktop browser
          │  LiveView
   ┌──────┴───────┐        one WebSocket per machine, dialled by the runner
   │  mothership  │◄──────────────────────────────────────────┐
   │  (Phoenix)   │                                           │
   └──────────────┘                                    ┌──────┴──────┐
     accounts, agents, groups,                         │   runner    │  on each machine
     raw streams, screenshots,                         └──────┬──────┘
     reading Claude's stream                                  │ stdin / stdout
                                                       claude  claude  claude
```

- **Mothership**: the Phoenix app. Holds accounts, agents, groups, the raw
  stream of every agent and the screenshots. Understands what Claude says.
- **Runner**: a small program on each machine. Starts a process in a folder with
  a given environment, carries its input and output, keeps it alive, cleans up
  after it, and reports vitals. It never interprets the stream and does not know
  what Claude is.
- **Machine**: anything a runner runs on. This Mac is the first. To the
  mothership every machine is remote, including the one it runs on. A VM, a
  Linux server, a Fly machine or a Docker container is another machine with a
  runner in it.
- **Account**: a Claude subscription, signed in once on the mothership.
- **Agent**: one conversation with Claude Code. It has a folder, a machine, an
  account and a model. Its identity is Loopyard's, not Claude's session id.
- **Group**: a label the owner makes up ("Boringware"). An agent carries at most
  one. Nothing else reads it; it is not tied to folders, accounts or machines.

Three things are kept apart on purpose: where a process runs (machine), what
runs (the harness, Claude Code today), and how a machine came to exist
(provisioning, not built).

### What passes between mothership and runner

Plain Elixir terms, serialized with Erlang's external term format, one term per
WebSocket frame, decoded with `:safe` and accepted only if they are in this
vocabulary (`runner/lib/loopyard/wire.ex`). The runner dials the mothership's
normal web address and presents a join token in a header; without a known token
the connection is refused before a frame is read.

| Direction | Message | Meaning |
|---|---|---|
| to runner | `start` | run this program with these arguments, in this folder, with this environment. Asking twice starts it once. |
| to runner | `input` | a line for that process's stdin |
| to runner | `stop` | end the process and everything it started |
| to runner | `ack` / `resume` | "I have stored output up to line N" / "send again everything after line N" |
| to mothership | `hello` | which machine this is, the wire version, what is installed, and the processes it is running with their last line number |
| to mothership | `started` / `start_failed` | the answer to `start` |
| to mothership | `output` | one line the process printed, untouched, numbered |
| to mothership | `exited` | the process ended, with its status and the tail of its stderr. It is the last numbered item. |
| to mothership | `gone` | the answer to anything about a process the runner does not have |
| to mothership | `vitals` | every five seconds: each process's memory and children, and the machine's load |

The runner numbers output lines and keeps them until acknowledged. After a
dropped connection or a mothership restart the mothership asks to resume from
the last line it stored, so nothing is lost or shown twice.

Input is not acknowledged yet. See [Known gaps](#known-gaps).

### Accounts

- `claude setup-token` produces a one-year token for an account. It is pasted
  into the Accounts page once. The mothership keeps one per account in a file
  only the owner can read and hands it to the runner for each process, which
  sets it as `CLAUDE_CODE_OAUTH_TOKEN` in that process's environment. A sign-in
  made with Loopyard 1 can be imported with one tap instead.
- No machine is ever signed in to Claude. Four machines means four runner
  installs and no extra Claude sign-ins.
- The runner starts Claude with a clean environment. A stray `ANTHROPIC_API_KEY`
  would otherwise take precedence and bill the API.
- The token is passed in the process environment, never on a command line, never
  written to disk on the machine, never in a transcript or log. The agent on
  that machine can read its own environment, so an account should only be used
  on machines trusted with it.
- Moving an agent to another account: stop its process, start a new one with the
  other account's token, resume the same Claude session (see the measurement
  below). A "drain" first asks the agent to reach a stopping point and note
  where it is, with a time limit. If the account is already out of quota the
  ask is skipped, because it could not answer.
- The move is the owner's one tap. Automatic rotation between accounts is not
  built.

## How it is built

Two Elixir projects in one repository: about 5,600 lines of code and 1,200 of tests.

**The runner** (`runner/`). One GenServer per OS process (`proc.ex`). It starts
the program from a clean environment plus what the mothership gave, sends
stderr to a file so it never mixes into the stream, numbers stdout lines, and
keeps them until acknowledged. It remembers the process's descendants and kills
them when the process ends, is stopped, or the runner goes down. `link.ex`
dials the mothership and reconnects; processes keep running while it is down.
`single.ex` makes sure only one runner works out of a state directory.

**The mothership** (repository root).

- `lib/loopyard/store.ex`: accounts, machines and agents as small JSON files
  under `LOOPYARD_HOME` (default `~/.loopyard2`, mode 0700), cached in memory.
  No database.
- `lib/loopyard/agents/log.ex`: each agent's record, `agents/<id>/log.jsonl`,
  appended and never rewritten. Every line Claude printed, every line Loopyard
  wrote to it, and what Loopyard did (started, stopped, moved).
- `lib/loopyard/artifacts.ex`: images in the stream are moved out to
  `agents/<id>/artifacts/<sha256>.<ext>` and served only by agent and hash.
- `lib/loopyard/claude/reader.ex`: the only code that understands what Claude
  prints. A pure fold from record entries to changes in the conversation
  (`lib/loopyard/transcript.ex`). Tested against captures of the real CLI in
  `test/fixtures/claude/`.
- `lib/loopyard/agents/server.ex`: one GenServer per agent. It can die at any
  time: on the way back it reads the record and asks the runner to resume from
  the last stored line.
- `lib/loopyard_web/`: four LiveView pages (agents, one agent's chat, accounts,
  machines), the runner's socket, and the route that serves images.

**An agent's life.** Nothing runs until the first message. Then the mothership
asks the agent's machine to start `claude` in the agent's folder with the
account's token, sends `initialize`, and waits for the process to print a line.
Only then is anything the person wrote handed over, so a process that dies on
the way up takes nothing with it. Each message is written to the record before
it is sent. A message written while no process is up, or while the machine is
away, is kept and delivered when one is.

**Moving to another account** (`server.ex`, `begin_move/3` onward):

1. If a turn is running: interrupt it, then ask Claude for a note of where it
   is. Skipped when the account is out of quota (it could not answer), when
   nothing is running, or when the owner chose "Move now".
2. Stop the process.
3. Change the agent's account and start a new process, resuming the same
   Claude session.
4. If a turn was cut off, ask Claude to continue, naming the tools that were
   running when it stopped.

Each step has a time limit (20 s, 3 min, 20 s) after which the next is forced.
If the CLI cannot find the session, a new one is started and handed Loopyard's
own record of the conversation.

**What keeps it safe.** It listens on loopback unless `LOOPYARD_BIND` says
otherwise, and then refuses to start without `LOOPYARD_PASSWORD`, which every
page asks for. Tokens are in owner-only files, are passed in a process's
environment and nowhere else, and a form field named `token` is never logged.
What Claude writes is rendered as Markdown with raw HTML shown as text and
script links emptied. Pages may load nothing from other sites, so an image
address in agent output is never fetched. An image is addressed only by agent
and content hash; no request can name a path.

## What was measured

All on Claude Code CLI 2.1.329, macOS, driven directly over stdio with
`claude -p --input-format stream-json --output-format stream-json --verbose`
from a clean environment. "Observed" means seen in a real run on 2026-12-01.
Sanitized captures are in `test/fixtures/claude/`.

| Behaviour | Status |
|---|---|
| Several user messages over one long-lived process | observed |
| `initialize` control request returns the model list, commands and pid | observed |
| `set_model` control request changes the model for the next turn | observed |
| `interrupt` ends the turn (`error_during_execution` / `aborted_streaming`); the same process answers the next message | observed |
| Partial text arrives as `stream_event` deltas with `--include-partial-messages` | observed |
| Each turn emits a `rate_limit_event` with the account's weekly window, its utilisation and reset time | observed |
| `result` carries usage, an estimated cost and the context window size | observed |
| Reading an image file returns the image as a base64 block in the tool result | observed |
| Permission prompts arrive as `can_use_tool` control requests when `--permission-prompt-tool stdio` is passed; allow and deny both work | observed (forced with an `ask` rule) |
| `AskUserQuestion` arrives as a `can_use_tool` request; answering with `updatedInput.answers` works | observed |
| Sub-agents: `task_started` / `task_updated` / `task_notification` system events with description, type, prompt and depth; their messages carry `parent_tool_use_id` with `--forward-subagent-text` | observed |
| A new process resumes a session with `--resume <id>` on the same account | observed |
| **A different account resumes a session started on another account** | **observed** (see below) |
| `get_usage` and `get_context_usage` control requests answer; with a setup-token `get_usage` reports no plan limits | observed |
| Background commands the agent starts run in their own process groups and survive the CLI being killed | observed |
| The CLI does not exit on stdin close while a background command is running (waited 30 s) | observed |
| The macOS keychain entry for a login is named per `CLAUDE_CONFIG_DIR` (`Claude Code-credentials-<first 8 hex of sha256(dir)>`) | observed |
| Claude emits `system/init` at the start of every turn, not once per process | observed |
| The first line a new process prints may be a hook line (`hook_started`) or the answer to `initialize`; nothing is printed before input | observed |
| `result.queued_turn_count` says whether more turns follow | observed |
| Every Bash command is a task (`task_type: local_bash`); `is_backgrounded` tells the ones left running from ordinary ones. A sub-agent is `local_agent`. | observed |
| A turn can end while a background command runs; when it finishes the CLI starts a new turn by itself | observed, including while the mothership was down |
| `initialize` reports where the token came from by name (`tokenSource: CLAUDE_CODE_OAUTH_TOKEN`), never its value | observed; the value was searched for in the record and logs and not found |
| The permission mode is whatever the machine's Claude settings say (`bypassPermissions` on this Mac); Loopyard does not set it | observed |
| An Erlang port reports a process's exit only once every holder of its stdout has closed it, so a background child hides its parent's death | observed; the runner watches the process itself |
| Moving a working agent: from the interrupt to continuing on the other account took about 5 s, of which Claude's 1,000-character note took 3.4 s | observed once |
| The exact shapes of the control protocol | not in the public docs; taken from runs and the Agent SDK's type definitions, so treat as version-dependent |

### Resume across accounts

A short session was created on one subscription account (token in the
environment, default config directory). Its transcript was then resumed by a
second, separately signed-in subscription account. The second account answered
from the earlier conversation. The two accounts reported different weekly limit
windows (different utilisation and reset times), so they were distinct. The
transcript contained a signed thinking block, which was accepted.

Through the product itself, one session was carried across four processes: a
restart of runner and mothership, a move in the middle of a tool call, and a
move while idle. Both "accounts" in that run were the same sign-in under two
names, because only one account's token was at hand.

Not yet tested: two different accounts through the product (each piece is
verified, the combination is not), long sessions, and the larger models.

### Provider terms

A documentation pass (not rechecked line by line) found that Anthropic's legal
page permits signing in to the unmodified Claude Code binary with one's own
subscription, describes `claude setup-token` for headless use, and endorses
separate accounts on one machine. It does not address moving work to another
account when one reaches its limit. The owner has stated his use is within his
terms. Loopyard runs only the unmodified CLI, never proxies inference, and never
shares credentials between people.

## Decisions

**Start from scratch; pull in only the good parts of V1.** V1 (86,000 lines) is
organised around "every harness runs in a Docker container that the server
reaches with `docker exec`". 228 of its 470 source files mention Docker,
volumes, containers or ports, including 16 of the 36 files in its agent runtime.
The seam is in the wrong place for this product: here the runner owns the
process and the mothership attaches. The part worth keeping is the chat
rendering, composer and design system, roughly 5% of the code.
*Would change if:* the lifted UI turns out to need most of V1's agent runtime to
function.

**V1 is removed from this branch.** It stays on `main` and in history. Parts are
copied back as they earn a place.

**Pulled in:** the design system (type scale, spacing and colour tokens, the
Markdown styles) and the brand package. The chat, tool rows, question card and
message box were written new to V1's interface rules rather than copied: V1's
versions were tied to its agent runtime. Still to bring over: the logic that
drives `claude setup-token`.

**Parked:** the Docker work (returns as "a container is a machine with a
runner"); the waiting-on-you inbox and phone push.

**Not carried over:** compose, volumes and code sync; the port registry and
proxies; the terminal and SSH server; the system pages; the ACP and Codex
adapters and the containment machinery; system agents and the fleet watcher.

**Talk to Claude Code directly, no ACP.** The CLI's own stream carries
everything needed, including images, questions, permissions and sub-agents. ACP
flattened tool results to text and hid screenshots.

**Runner dials home over a WebSocket; it does not join the Erlang cluster.**
Clustering is all-or-nothing trust: any node can run any code on any other. The
mothership holds every account's token and the runner machine is where an agent
runs arbitrary commands. Dialling home also works through NAT. The cost is that
remote inspection is limited to what the runner reports.
*Would change if:* every machine is equally trusted and the vitals report proves
too thin.

**Erlang terms on the wire, Elixir on both ends, one codebase.** No JSON schema
to invent or keep in step. A single-file runner (Burrito) is planned for the
second machine; untested here.

**The runner is dumb.** It carries lines. Understanding a harness is one module
on the mothership, so improving how Claude's stream is read never needs runners
redeployed, and another harness later is another module.

**The raw stream is the record.** The mothership stores each agent's lines as
they arrived (images moved out to files) and builds the chat from them. A better
reading of the stream then applies to old conversations too.

**Agents on this Mac use the owner's own Claude setup**: his `~/.claude`
skills, hooks, plugins and permission settings. Permission prompts and
questions that do arise are shown in the chat.

**Groups are loose labels.** Decoupled from folders, accounts and machines.

**Files, not a database.** A handful of accounts and machines, tens of agents,
and an append-only record per agent. JSON files are enough, can be read with a
text editor, and leave nothing to migrate.
*Would change if:* agents number in the thousands or records need searching.

**Streamed text is shown but not kept.** With partial messages on, Claude sends
each piece of text as it is written and then the finished message. Only the
finished message goes in the record; the pieces would double its size and say
nothing more.

**A process is up when it prints its first line**, not when the runner says it
started. A session that cannot be resumed fails after starting and before
printing.

**The mothership depends on the runner project** for the wire vocabulary, so
there is one definition of it. The runner starts idle inside the mothership
unless given a URL. The tests use that to run the real runner link in the test
VM against the real endpoint.

**The local runner is a separate, detached program** started by the mothership
(`lib/loopyard/local_runner.ex`) and left running. It owns the processes, so it
has to outlive a mothership restart.

**One front door.** Loopback by default, a password on every page when it is
not. No user accounts: there is one owner.

## Evals

What each row would take to pass, and what has actually been shown. "Real run"
means real Claude Code on this Mac on 2026-12-01, driven through the pages in a
browser at 375 px wide. No real phone has been used yet.

| | Scenario | Status |
|---|---|---|
| E1 | Server development: change a small Rails app, run tests, show a browser screenshot on a phone. Also on an existing Linux server. | **Not run.** Shown in a real run: an agent ran commands and edited files in a folder, and an image it made showed inline. The runner has not been run on Linux. |
| E2 | iOS: build a SwiftUI app, run it in the simulator, show the screenshot, change it, show again. | **Not run.** |
| E3 | macOS: build and launch a native app, show its window. | **Not run.** Needs an answer to the Screen Recording question below. |
| E4 | Continuity: start a long task, close the browser, reconnect; no lost output, no second execution. | **Passed for a mothership restart.** Real run: the mothership was down about 50 s while Claude finished a command; the answer it printed meanwhile arrived once, from the same process, and the open page reconnected and showed it. Tests cover a dropped link and a killed agent server. Restarting the runner ends its processes; the next message resumes the session (real run). |
| E5 | Account move: two accounts, drain and move mid-task, move while idle, move after a forced stop. | **Mechanism passed, with one sign-in under two names.** Real run: moved mid-task with a note and continued from the right line; moved back while idle. Tests cover "Move now", an account out of quota, and a session that cannot be resumed. Not done: two different accounts, and an account that is really out of quota. |

## Known gaps

- **Input is not acknowledged.** A line written to a link that dies at that
  instant is recorded as sent and never arrives; the agent then shows "Working"
  with nothing happening. "Stop the process" and sending again recovers. The
  fix is to number input the way output is numbered.
- **A second real account** has not been added, so E5 has not been run across
  two accounts.
- **Permission mode** is not Loopyard's to set yet. An agent runs with the
  machine's own Claude settings; where those ask, the request shows as a card.
- **No real phone yet.** The iOS keyboard, safe areas and the home-screen app
  are untested. Reaching it from a phone needs `LOOPYARD_BIND` on a private
  network address and a password.
- **Not a service.** It is run with `mix phx.server` in development mode.
- **The folder picker lists folder names** in the owner's home directory to
  whoever can open the page.
- **A conversation shows its last 400 items**; there is no way to scroll
  further back or search.
- **Two runner tests are sensitive to timing** and failed about one run in
  fifteen while this Mac was under very heavy load from other work.
- **In the move panel on a phone** a long account name is cut short when both
  buttons show.

## Deferred

Other machines (VM, Docker, Fly, Linux) and the single-file runner; Codex;
tunnels to dev servers; the waiting-on-you inbox and push; automatic account
rotation; a sub-agent tree beyond nested rows; moving an agent between
machines; a guided `claude setup-token` sign-in.

## Open questions

- Does resume across accounts hold for long sessions and the larger models?
- Screenshots that need macOS Screen Recording permission: which process must
  be granted it when the runner is started detached by the mothership.
- Does a copied, unsigned single-file runner run on macOS without a quarantine
  prompt.

## Next action

1. Add a second account (`claude setup-token`, paste it on the Accounts page)
   and run E5 across two real accounts.
2. Number and acknowledge input.
3. Reach it from a real phone and run E1.
4. E3, then E2, once the Screen Recording question is answered.

## How to run

```bash
mix setup
```

```bash
mix phx.server
```

Then open http://localhost:4040. `mix setup` fetches dependencies for the app
and the runner and builds the page assets. The mothership starts its own runner
for this machine (log: `~/.loopyard2/runner.log`). Add an account on the
Accounts page, make an agent, send it a message.

In a checkout where another server holds `_build`, put
`MIX_BUILD_PATH=$PWD/_build/dev` in front of both commands.

| Setting | Default | |
|---|---|---|
| `LOOPYARD_PORT` | 4040 | |
| `LOOPYARD_HOME` | `~/.loopyard2` | accounts, tokens, machines, every agent's record |
| `LOOPYARD_BIND` | 127.0.0.1 | an address on a private network to reach it from a phone; needs the next one |
| `LOOPYARD_PASSWORD` | none | asked for on every page (user `loopyard`) |

Another machine: add it on the Machines page, which shows a join token once
and the command to start a runner there with it.

Tests:

```bash
mix test
```

```bash
cd runner && mix test
```
