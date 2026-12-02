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
WebSocket frame. The runner dials the mothership's normal web address and
presents a join token; the mothership accepts only this vocabulary from it.

| Direction | Message | Meaning |
|---|---|---|
| to runner | `start` | run this program with these arguments, in this folder, with this environment |
| to runner | `input` | a line for that process's stdin |
| to runner | `stop` | end the process and everything it started |
| to runner | `ack` / `resume` | "I have output up to line N" / "send again from line N" |
| to mothership | `hello` | which machine this is, what is installed, runner version |
| to mothership | `output` | one line the process printed, untouched, numbered |
| to mothership | `exited` | the process ended, with its status |
| to mothership | `vitals` | a short health report every few seconds |

The runner numbers output lines and keeps them until acknowledged. After a
dropped connection or a mothership restart the mothership asks to resume from
the last line it stored, so nothing is lost or shown twice.

### Accounts

- `claude setup-token` produces a one-year token for an account. The mothership
  stores one per account and hands it to the runner for each process, which sets
  it as `CLAUDE_CODE_OAUTH_TOKEN` in that process's environment.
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

## What was measured

All on Claude Code CLI 2.1.329, macOS, driven directly over stdio with
`claude -p --input-format stream-json --output-format stream-json --verbose`
from a clean environment. "Observed" means seen in a real run on 2026-12-01.
The captures live in `test/fixtures/claude/` once the stream reader lands.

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
| The exact shapes of the control protocol | not in the public docs; taken from runs and the Agent SDK's type definitions, so treat as version-dependent |

### Resume across accounts

A short session was created on one subscription account (token in the
environment, default config directory). Its transcript was then resumed by a
second, separately signed-in subscription account. The second account answered
from the earlier conversation. The two accounts reported different weekly limit
windows (different utilisation and reset times), so they were distinct. The
transcript contained a signed thinking block, which was accepted.

Not yet tested: long sessions, the larger models, a session stopped in the
middle of a tool call, and resume where both accounts use an environment token
in one config directory (the mechanism the product uses; the pieces are each
verified, the combination is not).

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

**Pull in:** the design system and brand package; streaming markdown, tool cards
and the question card; the composer behaviour (instant send, queue while busy,
never lose a message, phone keyboard rules); the logic that drives
`claude setup-token`.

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

## Evals

| | Scenario | Status |
|---|---|---|
| E1 | Server development: change a small Rails app, run tests, show a browser screenshot on a phone. Also on an existing Linux server. | not started |
| E2 | iOS: build a SwiftUI app, run it in the simulator, show the screenshot, change it, show again. | not started |
| E3 | macOS: build and launch a native app, show its window. | not started |
| E4 | Continuity: start a long task, close the browser, reconnect; no lost output, no second execution. | not started |
| E5 | Account move: two accounts, drain and move mid-task, move while idle, move after a forced stop. | feasibility shown (resume across accounts); not built |

## Deferred

Other machines (VM, Docker, Fly, Linux) and the single-file runner; Codex;
tunnels to dev servers; the waiting-on-you inbox and push; automatic account
rotation; a sub-agent tree beyond nested rows; moving an agent between machines.

## Open questions

- Does resume across accounts hold for long sessions, the larger models and a
  session stopped mid tool call?
- Screenshots that need macOS Screen Recording permission: which process must be
  granted it when the runner is started by launchd.
- Does a copied, unsigned single-file runner run on macOS without a quarantine
  prompt.

## Next action

Build the first slice: this Mac, one account, the runner as its own process, and
a phone chat that shows screenshots. Then a second account and the account move.

## How to run

Not runnable yet. This section is filled in with the first slice.
