# Loopyard 2

The one place for what Loopyard 2 is, why it is built this way, what has been
measured, and what to do next. Read this first, then check the code and tests it
links to. Update it in the same change as anything that makes it untrue.

Last updated: 2026-12-04.

## What it is for

One machine for coding agents, made of the computers you have, none of which has
to be reliable ("The model" says what that asks of everything here).

It began with one person, several Claude subscription accounts and one Mac.
Without it, changing account means signing out and in on every device, and a
conversation that runs out of quota is stuck with the account it started on.

Loopyard 2 fixes that:

- Add each Claude or Codex account once.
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

It runs. On this Mac real Claude Code was driven from a phone-width browser: it
answered, drew an image that showed inline in the chat, asked a two-part
question that was answered from a card, and kept working through a restart of
the mothership. One conversation was carried back and forth between two
different Claude accounts four times, on two different models, and finished its
work. Three agents then did real work from that same phone-width page, each in
a folder that did not exist before: a Rails app with tests and a server, an
iPhone app in the simulator, and a native Mac app, each showing its own
screenshots in the chat.

It is one command now. `loopyard server start` runs it from a single 12 MB file
that holds the program and its Erlang runtime; `loopyard runner start` is the
same file on another machine. What a person chooses is a flag, and nothing is
read from environment variables. The instance on this Mac runs that way, and
answered a real message through it. A hundred and sixty-three automated tests cover
the same paths.

There is a page for watching all of it, `/inference`: every agent with its status,
account, model, context and the Claude process behind it (pid, memory, how long
it has been up, child processes, and "Quiet for 12 min" when it is meant to be
working and has printed nothing); every account with its limit windows as bars,
the agents on it and what was spent on it; every machine; and one sentence when
another account is needed. It keeps itself current. Everything to watch has its
own address, so a window can be torn off and left open: an agent is
`/agents/<id>`, a sub-agent or a command left in the background inside it is
`/agents/<id>/tasks/<call>`, inference is `/inference`, and the tab of each says
what is happening ("shop · Needs you", "Compute 17 times 3 · Running",
"Inference · 2 working") even while nobody is looking at it. An agent's page lists
what is going on inside it under its bar, each a link to its page. Two
windows on one agent both follow it live. Someone else can follow one agent
without the password: its owner makes a watch link in the agent's panel,
`/watch/<token>`, which shows the agent, its sub-agents and its background
commands as they happen and has nothing on it that writes. The owner can end
a link, and whoever has it open is turned away at once.

It is not yet in daily use. Not done: the second account's own token (its
sign-in was reached another way for the eval, see [Evals](#evals)), a real
phone, a second machine (Linux included), a file that runs on machines other
than this one, a Mac that comes back by itself after a restart (the setting
is built; no Mac has been restarted with it). See
[Evals](#evals) and [Known gaps](#known-gaps) for exactly what was and was not
shown.

## The model

**A Loopyard cluster is one machine made of unreliable nodes.** Its nodes are
pooled CPU and memory. The person signs in, sets up and works with the one
machine; which node a thing runs on is a detail they can look up. A node is
what the rest of this record, and the pages, call a machine.

*One machine* means:

- An account is signed in once and works on every node. Nothing is signed in,
  installed or set up node by node; letting a new node in is the one step.
- A provider that can only be signed in on each node does not fit until its
  sign-in can be carried to all of them.

*Unreliable nodes* means any of them can sleep, drop off, restart, fill up or
never come back, at any moment, and that is ordinary:

- Nothing the cluster needs lives only on a node: accounts, conversations and
  settings are the mothership's. What a node holds is a copy or is in progress.
- Losing a node never signs an account out, stops work on other nodes or loses
  a message. Two nodes using one sign-in must not undo each other's.
- What was asked of a node may have happened or not. Asking again is safe.
- A node that is away is said calmly, and is picked up again by itself.

Where this is not true yet: an agent's folder is on one node. While that node
is away the agent waits for it, and work in the folder that was not pushed or
moved is lost if the node never returns. The mothership is itself one computer,
and the cluster is only as reliable as it is.

The parts:

```
 phone / desktop browser
          │  LiveView
   ┌──────┴───────┐        one Tether link per machine, dialled by the runner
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
  what Claude is. It is started with the folders it may start processes in
  (`--path`, `/` for the whole machine) and refuses a start anywhere else. That
  limits where an agent starts, not what Claude Code can reach once started:
  it is not a sandbox.
- **Machine**: anything a runner runs on. This Mac is the first. To the
  mothership every machine is remote, including the one it runs on. A VM, a
  Linux server, a Fly machine or a Docker container is another machine with a
  runner in it.
- **Account**: a subscription agents run on, Claude (Anthropic) or Codex
  (OpenAI), signed in once on the mothership.
- **Agent**: one conversation with Claude Code. It has a folder, a machine, an
  account and a model. Its identity is Loopyard's, not Claude's session id.
- **Group**: a label the owner makes up ("Boringware"). An agent carries at most
  one. Nothing else reads it; it is not tied to folders, accounts or machines.

Three things are kept apart on purpose: where a process runs (machine), what
runs (the harness, Claude Code today), and how a machine came to exist
(provisioning, not built).

### What passes between mothership and runner

Plain Elixir terms, each a Tether message (`Loopyard.Wire.Shapes`): Tether
lets only plain data through, and each side has a handler with one clause per
message, its guards the shape of every field; a message none matches is not
understood, and dropped. The runner dials (so it works from behind NAT) and the
mothership listens, on one of three links that end in the same handler
(`Loopyard.RunnerLink`), so nothing above them knows which one a runner came
over:

- **The socket file**, for the runner on the mothership's own machine: a Unix
  socket in a folder only its owner can open (in the home, or for a home whose
  path is too long for a socket, in a folder of the user's own under `/tmp`),
  the local join token proven as Tether's shared secret without being sent.
- **The machine link**, for every other machine: Tether over TLS 1.3 on the
  mothership's port plus two (4042 beside 4040; the plain-http guide is plus
  one, and a machine's kernel link plus three, below), at the address it
  listens at (`--lan`, `--bind`). Each end is known by
  its key. The mothership shows its own certificate (`Loopyard.ServerKey`);
  the runner checks the key in it against the pin it joined with inside the
  TLS handshake (`LoopyardRunner.Link.pinned/3`, its `verify_fun`): TLS 1.3
  sends the server's certificate first, so what fails the check never sees
  the runner's certificate, and nothing is said to it. Every certificate
  shown must carry the pinned key, so the machine links show only the
  server's own, never one an authority signed. The runner shows the
  certificate of its machine's own key,
  made on that machine when it joined (`LoopyardRunner.MachineKey`); TLS proves
  it holds the key, and the mothership looks the key's pin up among its
  machines. Nothing secret crosses, and no hello holds one. Tether's
  `secret:` was not used because it is one identity shared by every machine,
  and `identity:` (its own certificate authority) because it would be a second
  root of trust beside the server's key and would not let the runner hold the
  server to its pin; both ends' pin checks are ones Tether cannot see, so both
  are started `anyone: true`, which says exactly that.
- **The machine link through the relay**, for a machine that cannot reach the
  other (a laptop away from home, a Mac at another site): the same listener
  on loopback, started with remote access (`RunnerLink.start_relayed/1`). The
  runner dials the mothership's address at the relay and names the link's
  protocol (`loopyard.wire`) in its TLS hello, by ALPN. The relay carries it
  sealed, as it carries every visitor, by the name in the hello; the
  mothership's end of the relay reads the hello (the one part of TLS in the
  clear, `Relay.Hello`) and hands a connection that names the protocol to this
  listener instead of to the web. TLS runs between the runner and the
  mothership, so both keys are proven exactly as on the machine link, and the
  relay sees the name, the protocol's label and the sizes, never what is said.
  Nothing in the relay changed for it. A machine is let in this way only while
  remote access is paid for (`Loopyard.Remote.Shop.covered?/0`, below); one
  that is not is told `refused` at its hello and let go. When the shop's
  answer leaves machines uncovered, the machines linked this way are let go
  at once (`Loopyard.Remote.Shop`, `Machines.cut/1`) and meet the gate as
  they link back; a lapse by time alone is met at their next hello. Direct
  links are never gated.

Both machine listeners give a connection five seconds in all for TLS, its
hello and the key check (`handshake_timeout:`); the relayed one holds at most
64 machines, and the server's end of the relay hands on at most 32 visitors
at once, turning away the rest as it does a port nobody serves.

A machine is let in by hand, as a device is (`Loopyard.Machines`). Its
command's code buys a request, not a place: the runner shows the code,
the Mac's name, model and macOS and its key's certificate, and waits. The
request is bound to that key, and an owner sees it as a card wherever
machines are (Add a machine's second step, Machines, `/machines/asking`,
the column of every owner's pages, and over a phone's Home and places,
where the column is not beside the page: `AskingLineLive`), and presses
Allow or Not mine. The card is one glance: the sentence, one line of facts
(model, macOS, the way it came, when), and one quiet line with the last
eight characters of the key that Terminal printed there ("This Mac's key
ends"), a second look rather than the check, since the command is a secret
only an owner was shown and the request is bound to the key that asked. Until then the key is not a machine's, so the machine link refuses it
before any message; the runner waits over pinned https
(`POST /machines/join/<code>/wait`, held up to ten seconds) rather than on
the link. A request runs out after an hour, at most ten ask at once, and a
runner turned away or run out stops and says what is left to remove. The
code stays because it bounds who can ask at all: without it anyone who
reached the server could fill the list.

Removing a machine, or giving its key to another with a new command (which
asks and is allowed the same way), cuts the link of the runner holding that
key at once and tells its agents. Remove machine works whatever is on the
machine, since it is how a machine that misbehaves is cut off: the machine
goes first, then the agents that lived on it are archived (they cannot run
anywhere else). A key the server does not know completes the TLS handshake
and is turned away by the key check that follows, before any message. A removed machine's runner is told first
(`{:removed, name}`, added to the vocabulary without moving its version):
it logs "<Loopyard> removed this Mac.", forgets its key, stops with status
0 and takes itself off launchd (its plist goes before the bootout, so the
next login does not start it again); started by hand beside a login item,
it says the one command that removes that. The server closes the
machine's kernel link from its end as it removes it
(`Loopyard.Kernels.close/1`, and for both machines when a key is given to
another), so a kernel linked while its runner was not attached does not
stay up until its link next drops; it dials again and is turned away. A
runner whose key the server
does not know (removed while away, a home restored from before it joined)
says so once in plain words and asks again every five minutes, and one
started with no key at all stops the same way instead of being restarted
by launchd for ever. Its kernel does the same (2026-12-21): `Keel.Link`
tells the key check's refusal (Tether's `dial_error` `{:refused,
:not_allowed}`, said by the server in the handshake) from a dial that
failed on the way (refused or cut connection, timeout, TLS alert), says
the first once in the runner's words, lets the link go and dials again
only every `unknown_ms:` (five minutes), running its bundle meanwhile;
the second is dialed again at 0.5 to 5 s as before, so a machine is back
within seconds of an ordinary outage or a server restart. It used to
redial through the relay every few seconds for ever. Tether's own line for a refused dial is kept out of
the runner's log (`LoopyardRunner.CLI.quiet_dials/0`): the link says it.

**Start at login (2026-12-20).** Every machine's page, this server's own
included, has one setting in This machine: Start at login, On or Off,
tapped open to change it (an owner's). It shows what launchd on that Mac
says, never a stored wish (`LoopyardRunner.Login.report/2`): the runner
reads whether its launchd agent's file is there, whether launchd has it
loaded (`launchctl print gui/<uid>/ai.loopyard2.runner`) and whether it is
turned off (`launchctl print-disabled`), and how it was itself started
(`XPC_SERVICE_NAME`), and says it as the "login" fact in every `hello`. For
this server's own machine the server says it for its own agent, named for
its port (`ai.loopyard.local-<port>`, so :4040 and :4050 on one Mac have
two); the runner it starts says nothing. Off is
`launchctl disable`: launchd keeps it across restarts, the file and its
flags stay, and the process doing it keeps running until the Mac restarts
or it is stopped (rewriting the file with RunAtLoad off means nothing until
it is loaded again, which ends the process; removing the file loses the
flags). On is `launchctl enable`, writing the file first when there is none,
as `runner install` would from this start's flags; it is not loaded while a
runner started by hand runs, since the copy launchd started would find the
folder held and stop every ten seconds, so it starts at the next login.
`server install` and `runner install` enable before they load, or launchd
refuses an agent that was turned off. The change goes over the link as
`{:set_login, on}`, and the runner answers `{:login, report}`; both were
added without moving the version, and an older runner, which says no
"login" fact, is sent nothing and shows "Needs an update".

A per-user agent starts at login, not at power-on, so under the setting one
line says what a restart does on that Mac: with automatic login on (`defaults
read /Library/Preferences/com.apple.loginwindow autoLoginUser` is that
user), "After a restart this Mac logs in and Loopyard comes back by itself";
otherwise it waits at its login window and comes back when someone logs
in, with where to turn automatic login on, or, with FileVault on (`fdesetup
isactive`), that macOS does not allow automatic login with FileVault so
someone must unlock it. A runner or server started in Terminal says
"Started by hand in Terminal; it will not come back after this Mac
restarts", in the warning colour with Turn on under it: not coming back is
the exception. Nothing else is in colour unless launchd refused a change.
Only `LoopyardRunner.Login` touches launchd, through an injectable system
(`LoopyardRunner.Login.Mac`; `Login.Fake` in tests).

**The server adds itself (2026-12-20).** Turn on works for the server
however it was started, and writes what `server install` writes: one
description of a server, `Loopyard.CLI.login_spec/3`. The program is the
packed file it was started as (`LOOPYARD_EXE`: `~/.local/bin/loopyard`
under `loopyard-live`, which deploys over that very file; a file started by
hand, its own path), then `server start --port <port>`, the flags it was
given (`--lan`, `--bind`, `--path`, `--ports`, `--url`, `--relay`,
`--relay-name`, `--relay-key`), and `--home <home>`; PATH as it was
started, without the unpacked build's own folders; the log
`<home>/server.log`. Relay settings come from those flags or from the
Remote access page's choice kept in the home, never from the environment.
A development server (no packed program) says "This is a development
server; start at login is for an installed Loopyard" and offers nothing.
Started by hand, the server also says in Terminal that it will not come
back after a restart, and where to turn it on; it is never turned on for
the person.

No double start, by construction: the agent's name is the one `loopyard-live`
gives the job it submits (`ai.loopyard.local-<port>`), and launchd keeps one
job to a name, so the two can never both be loaded. Turn on never loads the
agent while the server runs (it would find the port and its folder held);
it is loaded at the next login, or at `loopyard-live`'s next deploy, which
removes its submitted job and bootstraps the agent (`bin/live`'s header
says which verbs, and why). `server install` takes whatever launchd keeps
under the name off first (`bootout` for the agent, `remove` for a submitted
job), stops one started by hand, and loads the agent; after the page, or
twice, it ends the same. `runner install` stops a runner started by hand
the same way. `server uninstall [--port N]` removes the agent and leaves a
submitted job running. A server kept by a launchd job of another name is
still that job's, and is not changed from the page.

Add a machine shows its command as it opens: the owner's one live command
for a new machine (`Machines.command/1`, the code kept owner-only under
`machines/commands/<person>` while it can be shown), so a reload, a
reconnect, a second tab or another device shows the same one and never
cancels one just pasted. A new one is made only when there is none, it was
used, its request was answered or it ran out; one that runs out with the
page open is replaced by itself. A command made for setting a machine up
again on its page cancels the one that page made before. The machine's page
shows the end of its key as Terminal printed it. Adding, allowing, setting
up again and removing a machine are an owner's.

This Loopyard has one name wherever a person reads it (`Loopyard.name/0`):
the computer's, unless it was given one of its own. Home's title and the
column said "Loopyard" until 2026-12-19 while the machine flow, the app's
list of servers and Terminal said the computer's name.

A runner given both prefers the machine link: it dials that first, falls back
to the relay when it cannot reach it for 15 seconds, and while on the relay
dials the machine link again every minute beside the link it has, moving over
only once that is up (`LoopyardRunner.Link`). The mothership tells every
runner elsewhere where its relay is as it attaches and whenever that changes
(`relay_at`); the runner keeps it (`LoopyardRunner.RelayAt`), so one that
joined at home finds the mothership away. It tells them every address its
machine link listens at the same way (`link_at`; looked at every half
minute), and the runner keeps those too (`LoopyardRunner.LinkAt`) beside the
`--link` it joined with: it dials each in turn, the one that last worked
first, each for its share of the 15 seconds and at least five, so a
mothership with a new lease, a cable instead of Wi-Fi or a second card is
found again directly, from the relay too. With more than three addresses
the relay comes five seconds later for each; at most eight are tried (40 s).
Each address is a hint: what answers is held to the pin before anything is
said. The kernel's own link reads the same file before each dial
(`LoopyardLink.links/1`; The link, below, has its times). A program from
before layers dials `--link` only.
Told `refused`, it says why once,
leaves the relay alone for a minute, and goes on trying directly. The
WebSocket runners used to dial through the relay, and join tokens for any
machine but the mothership's own, are gone.

**Who remote access covers, for machines.** Loopyard Pro belongs to the
server, so a machine may link through the relay by the same rule as people
(`Loopyard.Remote.Shop.covered?/0`): the shop's last answer gave this server a
place that has not run out, or the shop was never heard from (it fails open).
It does not matter who subscribed. It is asked at each hello, so paying lets
the next one in.

| Direction | Message | Meaning |
|---|---|---|
| to runner | `start` | run this program with these arguments, in this folder, with this environment. Asking twice starts it once. |
| to runner | `input` | line number N for that process's stdin. Written once, in order, however often it is sent. |
| to runner | `stop` | end the process and everything it started |
| to runner | `peek` | the end of the file a background command of that process writes its output to |
| to runner | `unwelcome` | said to a runner from another version, with the version the mothership speaks, just before the link is closed |
| to runner | `refused` | said to a runner that came through the relay while remote access is not paid for (`:needs_remote_access`), just before the link is closed |
| to runner | `relay_at` | where the mothership is reached through the relay (`host:port`), or nil: said as a runner elsewhere attaches, and whenever it changes |
| to runner | `link_at` | every address the machine link listens at now (`["host:port", ...]`, best first, at most 16 read): said as a runner elsewhere attaches, and whenever they change; never empty |
| to runner | `set_login` | an owner turned start at login on or off on the machine's page: enable or disable the runner's launchd agent, and keep running |
| to runner | `set_awake` | whether the runner keeps its machine awake (Stay awake on its page): said as a runner offering it attaches, and when an owner changes it |
| to runner | `run_build` | the server runs another build than the runner's: its build, the program's SHA-256 and size, and `:idle`, `:now` (Update now) or `:retry` (Try again) |
| to runner | `build_good` | a runner on trial with this build attached: it becomes the program |
| to runner | `ack` / `resume` | "I have stored output up to line N" / "send again everything after line N" |
| to runner | `port_ready` / `port_refused` | the answer to `port_opened`: the addresses Loopyard serves that port at, or why it will not |
| stream, to runner | `{:port, proc, port}` | someone connected to Loopyard's port for this process's port: dial it on this machine's loopback and carry the connection's bytes on this Tether stream, both ways |
| to mothership | `hello` | which machine this is, the wire version, what is installed, the folders it may start processes in (`"roots"` among its facts; an older runner leaves it out), and the processes it is running with their last line number |
| to mothership | `started` / `start_failed` | the answer to `start` |
| to mothership | `output` | one line the process printed, untouched, numbered |
| to mothership | `exited` | the process ended, with its status and the tail of its stderr. It is the last numbered item. |
| to mothership | `taken` | "I have written input up to line N" |
| to mothership | `gone` | the answer to anything about a process the runner does not have |
| to mothership | `peeked` | the answer to `peek`: the file's last 32 kB as text, or nothing |
| to mothership | `login` | the answer to `set_login`: whether it starts at login now, as launchd says it (the same map as the "login" fact in `hello`) |
| to mothership | `update` | where taking the server's build stands: taking (bytes so far), waiting (agents), switching, ready, trying, failed (from, reason, went back) |
| call, to mothership | `build_part` | part N (256 KB) of the build with this hash, from the file; `:unknown_build` when the server has no such build now |
| to mothership | `vitals` | every ten seconds: each process tree's CPU and memory, and the machine's load, CPUs and memory |
| to mothership | `ports` | every port its processes have registered, said once after every `hello` |
| to mothership | `port_opened` / `port_closed` | a process registered a port it serves (with a name, and the pid and program name of what listens there if `lsof` can tell), or no longer does |

Both directions are numbered, and each side keeps what it sent until the other
says it has it. The runner numbers output lines and keeps them until
acknowledged; after a dropped connection or a mothership restart the mothership
asks to resume from the last line it stored. The mothership numbers every line
of input from 1 for each process, records it before sending, and sends again
everything the runner has not said it wrote whenever a runner comes back; the
runner writes each number once and in order. So nothing is lost or done twice
in either direction. A message the process ended without taking is not lost
either: it goes to the next process, in the order it was sent.

The port and connection messages were added without moving the version, as
`unwelcome` was: a runner from before them never sends them, and drops what it
does not know unread, so it keeps working and its agents simply have no ports.

The file messages (`files`, `file`, `unfile`) were added the same way, and so
were `set_login` and `login`: the server sends `set_login` only to a runner
whose hello said a "login" fact. `set_awake` likewise goes only to a runner
whose "services" fact names "awake".

The two sides must speak the same wire version (now 3). A runner from another
build is turned away. The one the mothership starts on its own machine is
replaced at once. One on another machine is told which version the mothership
speaks and brings itself up to it (`LoopyardRunner.Update`): it fetches the
mothership's build for its kind of machine from `/download/<file>`, held to the
mothership's key, runs it once to see that it starts, puts it in place of its
own program with one rename, and stops; launchd starts the new one where
`runner install` keeps it going, and a runner started by hand says to start it
again. If that fails it says why in its log once and goes on asking, at most
ten seconds apart (Tether's redial), told `unwelcome` each time: a run turned
away is let in beside the machine's place, never to it, so it neither replaces
the runner there nor is kept from hearing why. The Machines page shows the machine as "Needs updating" until a runner of the
right version attaches. A change to `Loopyard.Wire.Shapes.versions/0` without
the wire version moving is refused by Tether before `hello`, and is not caught
this way.

**Builds, updating, falling back (2026-12-20).** A build is the name the
packed program unpacks under (`id="…"` in `rel/launcher.sh`, the version and
the first twelve hex digits of the payload's hash), exported as
`LOOPYARD_BUILD` and said by `loopyard version` ("loopyard 2.0.0-dev (build
2.0.0-dev-c3ff0318c2d0)"). A runner elsewhere says its build and which
program it runs ("build", "program": `loopyard-macos-arm64`) in its hello,
with where an update stands ("update"). The server's build for that program
is the one it would hand out (`Loopyard.Builds`: the home's `downloads/`
file, else its own `LOOPYARD_EXE`), its build read from that file's
launcher, its SHA-256 worked out once per file. When the two differ the
server says so as the runner attaches: `{:run_build, build, sha, size,
:idle}`. Nothing else asks; a normal deploy that keeps the wire version
reaches every machine the next time it attaches, which a deploy causes.

The program comes over the machine link, never over https: the runner
pulls it with a Tether call per 256 KB part (`{:build_part, sha, n}`),
answered from the file at that place (`:file.pread`), so each end holds one
part. Tether sends anything over 64 KB in 64 KB pieces with other frames
between them, so an agent's output goes between the pieces of a part, and a
24 MB program is 93 calls one after another, never a queue. The parts go
into `loopyard.next.part` beside the program (0600, made exclusively; one
kept from before is taken up only for the same hash, as a plain file of
this user's that is checked after opening to be the file that was looked
at); a cut resumes from the last whole part, at once when the link comes
back or at the next offer. The whole file is then hashed against the hash
the server gave over the same key-checked link; only then is it made 0700,
renamed to `loopyard.next`, and run once (`version`, which also unpacks it)
to see that it says the build it was offered. A mismatch, a part of the
wrong size, or a program that says another build is refused (below) and
never run. The folder must be the owner's alone and the program a plain
file, or nothing is changed. The pinned https download is kept only for
`unwelcome` (a runner too old for the link to carry it), and says so.

`~/.local/bin/loopyard`, the path launchd starts, is always the last
program that proved itself on that Mac: it is never replaced by one that
has not. The runner switches when no process runs there that no keeper
holds, counting every few seconds while it waits; the page then says the
machine is behind, with Update, an owner's, which drains its agents first
(Update all machines, below; `:now` on the wire is what it sends once
they are held). It writes `loopyard.trial` (from, to, hash, a 180 s deadline) and
stops; a runner started by hand does not stop itself, and the trial waits
for its next start ("Update ready. … takes it the next time its runner is
started"). Stopping is what a restart has always done to agents: the
runner ends every process tree it runs (`Proc.terminate/2`); each agent
keeps its conversation, says "The agent was no longer running on the
machine. The next message starts it again", and does (seen in the run on
2026-12-20, with the stand-in agent).

The decision to try, and to go back, is in the launcher of the program at
the fixed path: the one known to run here, never the new one. At `runner
start` it claims the trial (a rename to `.trial.trying`), starts a watch
let go of from the shell, and execs `loopyard.next` named as the fixed path
(`LOOPYARD_EXE_AS`). The new runner says "trying" in its hello; the server
answers `{:build_good, build}` as it attaches; 30 s later, if it is still up and
its kernel is linked (where the one before was), the runner renames the trial
to `.trial.good` (a rename the watch can no longer win), hard-links the old
program to `loopyard.previous`, and renames `loopyard.next` over
`loopyard`: the switch is that one rename. If the new program ends before
that (it crashes at start, is killed, the Mac stops), the next start (launchd's
KeepAlive) finds `.trial.trying` and runs the old program instead; if it
runs but is not acknowledged within the deadline, the watch renames the
trial to `.trial.expired` and ends it (TERM, then KILL after 20 s), and the
next start does the same. Either way the trial becomes `loopyard.refused`
with the reason, the new program is removed, and a crash loop is one
bounce. A `.trial.good` with `loopyard.next` still there finishes the switch
at the next start. The refused build is said in every hello ("Update
failed, went back to <build>: <reason>", the one line here in the warning
colour, with Try again) and not taken again until the server offers another
build or an owner presses Try again (`:retry`). While its runner is away to
switch, the machine says "Updating", calm, for up to ten minutes.

An older runner (no "build" in its hello) is sent none of this and still
meets `unwelcome` when the wire version moves. The server's own machine's
runner is not updated this way: it runs the server's own program, which
`bin/live` replaces, and it is replaced when the wire version moves
(`Loopyard.LocalRunner`); its page shows its build.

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

Two Elixir projects in one repository: about 6,700 lines of code and 1,750 of tests.

**The runner** (`runner/`). One GenServer per OS process (`proc.ex`). It starts
the program from a clean environment plus what the mothership gave, sends
stderr to a file so it never mixes into the stream, numbers stdout lines, and
keeps them until acknowledged. It remembers the process's descendants and kills
them when the process ends, is stopped, or the runner goes down. `link.ex`
dials the mothership and reconnects; processes keep running while it is down.
`single.ex` makes sure only one runner works out of a state directory.
`ports.ex` keeps the ports its processes registered and the connections the
mothership carries to them, `tunnel.ex` is one such connection (the same
module at the mothership's end), and `mcp.ex` is the Loopyard tools a
Claude process is given.

**The mothership** (repository root).

- `lib/loopyard/store.ex`: accounts, machines and agents as small JSON files
  under the home (`--home`, default `~/.loopyard2`, mode 0700), cached in memory.
  No database.
- `lib/loopyard/agents/log.ex`: each agent's record, `agents/<id>/log.jsonl`,
  appended and never rewritten. Every recorded harness event, every line Loopyard
  wrote to it, and what Loopyard did (started, stopped, moved).
- `lib/loopyard/artifacts.ex`: images and PDFs in the stream are moved out to
  `agents/<id>/artifacts/<sha256>.<ext>` and served only by agent and hash.
- `lib/loopyard/inference/reader.ex` folds recorded harness events into changes
  to the conversation (`lib/loopyard/transcript.ex`). Tests replay captures
  from `test/fixtures/claude/` and `runner/test/fixtures/acp/`.
- `lib/loopyard/agents/server.ex`: one GenServer per agent. It can die at any
  time: on the way back it reads the record and asks the runner to resume from
  the last stored line.
- `lib/loopyard/ports.ex`: the ports agents registered, each with a
  listening port of Loopyard's own, and what accepts connections there.
- `lib/loopyard_web/`: the LiveView pages, the runner's socket, and the route
  that serves images.

**An agent's life.** Nothing runs until the first message. Then the mothership
asks the selected launcher to start the harness in the working folder with
the account’s credentials, sends `initialize`, and waits for the process to print a line.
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

**What keeps it safe.** It listens on loopback unless `--bind` says otherwise,
and then does not start until a password is set, which every page asks for.
Beyond loopback it speaks only TLS: the server makes its own key the first
time it is reached from the network (`Loopyard.ServerKey`, `tls/` in the home)
and a certificate for it that nobody signed. Runners know the server by that
key, not by its address or a signature (`Loopyard.Pin`, written as curl's
`sha256//…`): the join command carries it, the runner keeps it, and every
connection checks it before the join token is sent. So a LAN address,
Tailscale or a VPN all work alike, and nothing between them can read the
link, which carries the accounts' tokens. Plain http stays on loopback, for
the app and the runner on this machine; both listeners share the one port.
The password is typed at a prompt that does not show it and is kept as a
salted, stretched hash (`lib/loopyard/password.ex`); it is never a flag, and
neither is a runner's join token, because a command line shows in the process
list and stays in shell history. Tokens are in owner-only files, are passed in a process's
environment and nowhere else, and a form field named `token` is never logged.
What Claude writes is rendered as Markdown with raw HTML shown as text and
script links emptied. Pages may load nothing from other sites, so an image
address in agent output is never fetched. An image is addressed only by agent
and content hash; no request can name a path.

## Kernel

Built on branch `runner-kernel`, put together with forwarded ports on
Tether streams (branch `hermetic-runner`) in one build, and proven by hand
in the foreground with the packed program (`docs/testing-machine-links.md`,
D and E). Not deployed.

### Layers (2026-12-24, #157, #149)

The owner's direction: "the lowest level thing that boots is tiny with
minimal updates. We can sign this and name it. On top of that we can
start stacking." So a machine's software is a stack of layers. Only the
lowest is a program to the operating system; the rest is data it loads.

| layer | what it is | where its code is | how it changes |
|---|---|---|---|
| 0, boot | the launcher, the Erlang runtime, Elixir, `:keel`, `:loopyard_kernel` | the program | a new program: the runtime, or a fix to itself |
| 1, link | Tether, `:keel_link`, `:loopyard_link` (the server's pin, this machine's key, the ways to the server) | a layer | with any other update |
| 2, runner | `:loopyard_runner` and its helpers (keeper, pty) | a layer | nearly every build |

**A layer** is what a bundle was: a tar of beams, `priv`, consolidated
protocols and a manifest, named by the SHA-256 of its bytes
(`Keel.Bundle`). **A stack** is a list of layers, lowest first, named by
the SHA-256 of their names in order (`Keel.stack_id/1`). A layer says what
it stands on (`needs`: OTP, Elixir, the boot layer's build, and the stack
of layers under it) and runs on nothing else, since its protocols are
consolidated over exactly that. "Good" is said of a stack, never of a
layer.

**What the boot layer does** (`Keel.Stack`, no product words): finds the
stacks on disk, checks each file against its layer's manifest and each
manifest against its own ledger, loads the layers in order, enters each,
watches that the stack is called good in time, goes back by itself when it
is not, and says what it is doing and why it waits. It opens no
connection: Tether is not in it, no module of it calls `:ssl`,
`:gen_tcp`, `:inet` or `:httpc` (a test reads its beams), and OTP's own
TLS lies beside it as files of the runtime, on the code path only once a
layer asks for it (`runtime` in its manifest).

**What the link does** (`Keel.Link`): dials the server, says what runs,
fetches layers the server offers, and hands them to the boot layer
(`Keel.Stack.consider/2`, `take/3`). It passes on "good" and "now". It
decides nothing about what runs. What it does beside itself (asking,
fetching) ends with it, so the link after it is alone with the files.

**The trap, and the way out.** A bad link layer cuts the machine off from
what could fix it. So the boot layer trusts no layer to say it is well: a
stack on trial is good only when the *server* says so, over the link that
is itself on trial, once the runner above it has reached the server too. A
link that crashes, hangs as it starts, or runs and never links is not
called good within the gate (60 s), and the boot layer, whose timer it is,
puts the last good stack back, link included. Nothing in the layers can
stop that timer: a layer is entered in a process of its own that the boot
layer ends, and one that cannot be taken out ends the VM, whose next start
finds the trial written down and goes back.

**Good is said early, and counts late.** The server says good within a
second, so a stack that ended a moment later was good for ever, start after
start (seen on a real machine, 2026-12-24). It now counts once the stack
has run 30 s (`settle_ms:`), its fallback and the copy of its state kept
until then. The same for a program: it takes the installed place 30 s after
the server saw it, and only if its kernel is linked too, where the kernel
before it was. A good stack that later ends three starts in a row before
those 30 s is gone back from as well (`starts` in the store); a node
stopped in order, or that says it is leaving (`Keel.Stack.leaving/0`), does
not count.

**Only what differs is swapped.** Two stacks share their lowest layers
as far as those are the same; the rest is taken out from the top and put
in from there. A build that changes only the runner leaves the link up.

**Integrity, honestly.** A layer is taken only if it is what the server
this machine joined offered: its hash came over TLS 1.3 held to that
server's key. At every start each file is checked against the manifest and
the manifest against the ledger (`state.json`). This stops a damaged or
half-written file, a layer meant for another stack, and anyone but this
user (the folder is 0700, and one that is not is refused). It does **not**
stop a program running as this same user: that could rewrite the ledger
with the files. A signature by the server's key, checked at start, would
not either, since the pin it would be checked against lies in the same
folder and could be rewritten with it. It would only be worth its weight
with the pin kept where this user's programs cannot write. So there is no
such signature, and nothing here claims one.

**State** (`Keel.State`). A layer may keep files whose format changes. It
says so in its manifest: `state: %{name, version, reads}`. The boot layer
keeps one number per name (1 until said otherwise) and knows nothing else
of any format. When a layer's version is newer than the number, before the
layer starts:

1. the layer's migration module names the files it will touch
   (`touches/2`, paths in the machine's own folder);
2. the boot layer copies them aside (`snapshot/`, at most 64 MB and 4,096
   files, else the update is refused) and writes that down;
3. the layer migrates them (`migrate/2`), and the number moves.

The copy is kept until the server calls the stack good. Going back, for
any reason, puts the copy back before the old stack starts, so old code
never meets state written by new. A crash at any point is the same as
going back: the next start finds the trial and the copy. A layer that does
not read the number it finds is refused. There is no migrating down: an
older build is taken only if it says it reads the newer format. What was
written to a touched file during a trial that failed is lost with it.

**State in running processes.** Only keepers outlive a switch. A keeper
says its protocol version first, and `LoopyardRunner.Keeper` speaks a list
of them (`versions/0`). The rule: a runner starts keepers only of a
version that the build before it already reads (`starts/0`, held by a
test), so a new version ships twice, first read, then started. Then an old
keeper is adopted by the new runner, and one started during a trial is
adopted by the old runner after it went back.

### What makes a new program

`Keel.build/1` names a boot layer: layers are cut for it and run on no
other, and a machine whose program has another build is offered a program,
not layers. It is a hash of:

| in it | how | why |
|---|---|---|
| ERTS | version | beams and native libraries are made for it |
| `:kernel`, `:stdlib`, `:compiler`, `:crypto`, `:elixir`, `:logger` | version | the boot layer runs on them, and a VM cannot swap them under itself |
| `:keel` (6 modules), `:loopyard_kernel` (2) | MD5 of each beam | the boot layer's own code: no layer may carry it |
| `:asn1`, `:public_key`, `:ssl`, `:inets`, `:sasl`, `:os_mon` | version | lent to layers from the runtime's folder, so a layer leans on that exact version; nothing in the boot layer uses them |

Moved out of it, into layer 1: Tether (every module was in), Telemetry,
Keel's link, the machine's key, the server's pin and the ways. Not in it on
purpose: `rel/launcher.sh` and `rel/macos/loopyard.c`, which go along with
the next program there is. A fix to them alone that must reach every
machine needs a change in `:loopyard_kernel` to carry it.

Measured with `elixir rel/program_history.exs` over main's last 60 commits
(first parent): 2 were a new program for every machine as it was (a Tether
bump; the kernel's words for a key that is not known), at most 1 would be
now. That one changed `node.ex` and the kernel's own file in what is link
code today, so by content it is none.

### One design for updating a machine

1. **The installed program is the boot layer.** `~/.local/bin/loopyard`
   started as `runner start`, `runner acp`, `runner mcp` or `runner
   install-agent` boots only that; the link and the runner are never part
   of that boot. The file is the whole of Loopyard (a server is the same
   file), so a new one is 26 MB however little of it changed.
2. **It is replaced rarely, as programs always were**: when its build is
   not this server's, or it has none because it is from before the kernel.
   The server offers its program over the machine link (`{:run_build, …}`),
   and `LoopyardRunner.Upgrade` with the launcher's trial replaces it and
   falls back by itself when the new one does not prove itself.
3. **Layers carry the rest, every build.** A machine whose boot layer is
   this server's is never offered a program. It is offered this server's
   stack over the kernel link and swaps what differs in place, with no
   restart of the program, going back by itself when the new one fails.
4. **One way to move bytes.** Programs and layers cross in the same 256 KB
   parts, resumed the same way, written the same way (`Keel.Transfer`).
5. **One line on the page.** A machine's page and its row say one thing
   about its software (`LoopyardWeb.SoftwareLine`), as the machine says it:
   "2.0.9 (a1b2c3d4) is ready, waiting: 2 agents would be cut off",
   "Waiting to hear from Studio (10.0.0.5:4043: no answer; …)", "Trying
   2.0.9", "Went back from 2.0.9 to 2.0.8: it did not prove itself within
   60 s". On its page the last few steps are under it, a change of format
   on its disk and one put back among them.

**On disk** a machine keeps the program that runs, the one before it, one
waiting, and one more (`LoopyardRunner.Programs`); and the stack that is
good, the two before it, the program's own and one on its way
(`Keel.Stack`). Nothing goes before the new one was called good, and
nothing a process still runs from goes at all.

### Signing and naming

On a Mac the packed file is a native program (`rel/macos/`), because a
script has no name and cannot be signed as one thing.

- **The file** (`dist/loopyard-macos-arm64`, installed as `loopyard`)
  carries the launcher script and the compressed release as sections of
  itself, under its signature, and runs that script. Trying a new program
  and going back from it stays written once, in `rel/launcher.sh`, for
  every system.
- **`Loopyard.app`**, in the unpacked copy, stays in front of the Erlang
  runtime while it runs: it is the process launchd started, so Login Items,
  Activity Monitor and the firewall's list have a program called Loopyard
  to name, and the runtime and every helper are under it. It passes signals
  on, ends as the runtime ends, and leaves no runtime behind if it is
  killed. The runtime's own process is still called `beam.smp`.
- **Signed**: every Mach-O file inside, inside out, hardened runtime, the
  identifier `ai.loopyard.machine` (and `ai.loopyard.machine.<file>`),
  whatever is in the build. The runtime may compile as it runs and load
  libraries (`runtime.entitlements` says why for each); nothing else may.
  The helpers in the layers are signed ad hoc: a timestamped signature
  would make every build another layer.

**What the owner does, once.** Without a setting the signature is ad hoc:
whole, but naming no one, and macOS then knows a program by its exact bytes,
so a permission given to one build is asked for again by the next. With a
Developer ID certificate in the keychain, that name is what is remembered:

    # once: the certificate "Developer ID Application" (Xcode, Settings,
    # Accounts, Manage Certificates), and the credentials notarytool keeps
    xcrun notarytool store-credentials loopyard --apple-id <id> --team-id <team>

    # every release
    export LOOPYARD_SIGN_AS="Developer ID Application: <name> (<team>)"
    MIX_ENV=prod mix package
    codesign --verify --deep --strict -vv dist/loopyard-macos-arm64
    ditto -c -k dist/loopyard-macos-arm64 dist/loopyard-macos-arm64.zip
    xcrun notarytool submit dist/loopyard-macos-arm64.zip \
      --keychain-profile loopyard --wait

`LOOPYARD_SIGN_AS` is the only setting. A ticket cannot be stapled to a
bare executable (`stapler` takes apps, disk images and packages), so a Mac
that downloads it in a browser asks Apple the first time it opens; `curl`
and the machine link set no quarantine. Notarization looks inside the
file's own code, not into its compressed payload, which `Loopyard.app` and
the runtime are in; whether Apple's service asks more of it is not known
until it is tried.

**Other systems** have the same shape and are not built. Linux: the script
in front of the release as it is, the runtime in front of the process list,
named by its unit file; no signature is expected there. Windows: a
`rel/windows/` like `rel/macos/`, a native `Loopyard.exe` in front of the
runtime, signed with Authenticode, with the launcher's trial in it, since
there is no `/bin/sh`.

### Keel, and Loopyard on it

Keel can leave this repository as a move, not a rewrite. It is three
projects, so that what needs a network library is not in the boot layer:

- **`keel/`** (app `:keel`, depends on nothing): the boot layer.
  `Keel.Stack` (which stack runs, trying one, going back), `Keel.Store`
  (the disk), `Keel.Loader` (into and out of the VM), `Keel.State` (formats
  and undoing), `Keel.Local` (one-shot commands).
- **`keel/link/`** (app `:keel_link`, on Tether): `Keel.Link`, the
  contract (`Keel.Contract`) and `Keel.Transfer`. A layer on a node, a
  library on the mothership.
- **`keel/mothership/`** (app `:keel_mothership`): `Keel.Mothership`, its
  book, and `Keel.Bundle.cut/3` (`mix keel.bundle`). Every test of the
  three is here, with an example link and an example application.

No word of Loopyard, machines, runners, agents or relays is in their
names, messages, paths, logs or docs. The host supplies the rest as
options (`Keel.Stack`, `Keel.Link`, `Keel.Mothership` list them).

**Loopyard's own**: `kernel/` (`LoopyardKernel`: the store
`~/.loopyard-runner/layers`, the layers packed in the program,
`LOOPYARD_KERNEL_RUNS`, what is lent), and `kernel/link/`
(`LoopyardLink`: protocol `loopyard.kernel`, the machine's key
`LoopyardLink.MachineKey`, the server's pin `Loopyard.Pin`, the ways). On
the server, `Loopyard.KernelLink` (the listeners and the gate),
`Loopyard.Kernels` (the book, healthy when the runner the stack started
attached and says it runs that stack) and `Loopyard.Bundle` (the cut).

### What runs on a machine

**`runner start`.** The launcher boots the kernel (`-boot …/kernel`, a boot
script `mix package` writes holding only the boot layer's applications).
`Keel.Loader.confine/0` then takes every other library of the release off
the code path, so nothing of the link or the runner can load except from a
layer. It runs the last good stack from disk (else one of the two before,
else the program's own, taken as good). Its link layer then dials, and its
runner opens the machine link with the same command line, as it always has.
Offered another stack, the link fetches the layers that are missing and the
boot layer checks them, then switches once no layer says a switch would cut
something off (`waits/0`), asking every five seconds; Update now (`{:now,
hash}`) switches at once.

**A fresh machine** runs its own stack at once. The link makes no key and
dials nothing until the machine is one: the runner makes the key and asks
to join; once allowed the link dials at its next second.

**`runner acp`, `runner mcp`, `runner install-agent`** run the same stack
from disk and never connect (`Keel.Local`): the one the running kernel
named in `LOOPYARD_KERNEL_RUNS`, else good, else the one before, else the
program's own. Every file is checked against the manifest's hash first.

**The server's own machine** is the same path. `Loopyard.LocalRunner`
starts `loopyard runner start --socket …`, which boots the kernel; with
`--socket` its ways are none, so it dials nothing and runs the seed, which
is this server's own runner. Its program is replaced with the server's at
every deploy and it is offered no bundle, so the seed is always the newest
it should run: it runs first (`seed_first:`), before a good bundle kept
from the build before (else a runner started again after a deploy that
changed only runner code would run the old code for ever). A runner that
outlived a server update keeps running, as before, and comes up through
the kernel the next time it starts, unless it cannot carry ports (its
Tether is from before streams): then the server replaces it as it
attaches, once, and the one it starts boots the kernel (Ports, below).

### The link

**The port.** The kernel link listens on the web port plus three, because
a Tether listener owns its socket and speaks one protocol, so sharing the
machine link's port by ALPN would put a splicer in every runner's bytes and
make every runner come from 127.0.0.1, losing the per-address bound. With
`--lan` or `--bind` it listens where the machine link does; a firewall
that lets a machine reach the machine link must let it reach the port
above too. The join script needs no change: the kernel derives its port
from `--link`. Through the relay a kernel names `loopyard.kernel` by ALPN
and is handed to a loopback listener, as runners are by `loopyard.wire`;
the relay learns that name, the server's name, sizes and timing.

**The contract** (`Keel.Contract`; every field bounded and checked on
arrival). The link asks `{:hello, about, running, state}` and is answered
`:keep`, `{:run, offer}`, `{:retry, offer}` or `{:refused, text}`, an offer
being a stack's name and its layers, lowest first; it asks `{:part, hash,
n}` and is answered `{:part, n, bytes}` or `:no_such_part` (only of a layer
offered to it now, only while it is served); it tells `{:progress, event}`
(fetching, verifying, loading, waiting and for what, trial, good, rolled
back, refused, a format changed or put back; a flood of counts is heard at
most every 200 ms). The mothership tells `{:good, hash}`, `{:now, hash}`
and `:ask_again`.

**The state machine** is drawn at the top of `Keel.Stack`. A trial left by
a crash is refused at the next start, its state put back first.

**Its ways, and how long they take** (`LoopyardLink.ways/2`,
`Keel.Link`). The kernel link beside each address the runner keeps, the
one that last worked first, then beside `--link`, at most eight; the relay
only after each of those was tried. Fifteen seconds are shared among them,
five at least each.

| what happens | worst case |
|---|---|
| the address in use closes or refuses | noticed at once |
| it goes silent (a cable pulled) | noticed in 65 s: Tether's 45 s without a word, up to 15 s between its heartbeats, 5 s to close |
| then, another direct way answers | 15 s with up to three addresses, 5 s more for each after that |
| no direct way answers | the relay after that same time |
| on the relay, a direct way answers again | 60 s, and the link moves to it |

On a real machine (2026-12-24): 5.2 s and 5.6 s after the address in use
closed (10.6 s with one between that held another key), 46 s after it went
silent, the relay 16 s after both closed, and direct again 32 s after one
came back. An address that does not hold the server's key gets a TLS hello
and an alert: no certificate, no name, not a byte after.

### Moving machines over

**To layers** (this build), from the program before: as from any program to
the next. The old launcher tries it, its runner takes back what its keepers
hold, and 30 s after the server saw it the old program is
`loopyard.previous`. Its first start puts the packed layers in
`~/.loopyard-runner/layers`; `~/.loopyard-runner/kernel`, the old store,
goes when the program was called good.

**From 5d83e59c** (the program that takes builds over its link): it has
no kernel fact, so the server offers its program; the runner takes it,
the launcher tries it, the new program boots the kernel, runs its seed,
attaches, and the server acknowledges the build. A new program that fails
is gone back from by the old launcher, and the page says why in amber with
Try again. Proven with two such machines and a deliberately broken
program.

**From before 5d83e59c** (a runner that cannot take a build): it says no
build, so nothing is offered, and it keeps working on the unchanged wire.
It moves when someone runs its Set up again line, or when the wire version
next changes (`unwelcome`, the https download). Proven with the oldest
packaged runner (d52638e5): it joined this server and its agent answered.

### Security

Nothing is loaded before the pin and the hashes are checked: the server is
held to its pin inside the TLS handshake (a wrong server sees no
certificate and no application byte), the whole bundle is checked against
the offered hash, then every file against the manifest. The store refuses
a folder that is a link, not the user's, or open to others; the state file
is read only as a plain file; unpacked files are made exclusively,
owner-only, in a unique folder renamed into place. A hostile manifest is
refused before anything is unpacked: names outside `lib/<app>/ebin|priv`
and `consolidated/`, `..`, more than 10,000 files or 256 MB, unlisted or
duplicate files, wrong hashes, malformed apps, start or entry. The allow
rule: a bundle may carry no application the kernel has or could load, no
module the kernel has (its own, Tether's, OTP's), and only protocols in
`consolidated/`. A hostile kernel meets bounded hellos, parts only of its
own offer and in range, progress floods thinned, at most 16 connections
per address and 5 s to prove itself. TLS 1.3 only, both ways, and no
cleartext listener or dial (`no_clear_text_test.exs`). No log or error
carries a key: a failure to dial or to enter a bundle is said by its kind
alone. What the relay learns is above.

### Traps found

1. A manifest in ETF names atoms the kernel has never seen; JSON instead.
2. Unmounting by deleting consolidated protocols left none in embedded
   mode; the kernel's own are loaded back over them.
3. Protocols consolidated without the bundle's implementations leak a
   derived `Inspect`'s secrets; bundles carry their own consolidation.
4. A crash in TLS options printed the machine's private key in a crash
   report. The kernel says only the kind of failure; Tether should redact.
5. Starting the bundle's applications inside the kernel's own start
   deadlocked the application controller; it mounts after start.
6. Telemetry's beams differ by build folder, so the fingerprint names
   non-exact applications by version.
7. In interactive mode a release puts every library on the code path, so
   the kernel "had" the runner and refused its own seed; `confine/0`.
8. The kernel and the runner made the machine's key at once on a fresh
   join, and the server knew only the runner's (above).
9. A kernel unmounting while the VM shut down crashed in its terminate.
10. On this Mac, `XPC_SERVICE_NAME` set by a shell loop reads `0` inside
    the program, so a stand-in for launchd cannot make a runner stop itself
    to switch; a restart stands in (`docs/testing-machine-links.md`).
11. The server's own kernel ran its last good bundle before its seed, so
    after a deploy that changed only runner code, its runner started again
    ran the build before's (found putting the kernel and streams together);
    the seed runs first there (`seed_first:`).
12. macOS sets `XPC_SERVICE_NAME` to `0` in a forked child, so behind
    Loopyard.app no runner knew launchd kept it, and none would have
    restarted into a new program. The launcher gives the runtime the name
    it was started with.
13. Under the hardened runtime, `allow-jit` is enough for Erlang and not
    for the library that colours code on the server: macOS killed the
    server at the first page with code on it. `mix package` runs it now.
14. `codesign` of a bare file with an `Info.plist` beside it seals the
    folder, and the file moved elsewhere no longer verifies.
15. A consolidated protocol holds a chunk whose order changes from one VM
    to the next, so the same source was another layer each time.

### Ports, on the kernel

Forwarded ports ride Tether streams (below, under the decisions on ports).
On a machine that splits two ways:

- **The code that carries a port is the runner's**, in the runner's layer:
  `LoopyardRunner.Link.Handler.handle_stream/2`, `LoopyardRunner.Forward`,
  `LoopyardRunner.Ports` and `Loopyard.Wire.Shapes` (`max_streams/0`, 64).
  A change to any of them is a new bundle for the same kernel, taken when
  the machine is idle, never a new program: the kernel's build names only
  Keel's and `:loopyard_kernel`'s modules, and the runtime
  (`bundle_test.exs` changes `Forward` alone and the build stays).
- **Streams themselves are Tether's**, in the link's layer under it: the
  runner's links are made with that Tether, and a new one is a new layer. The server's three listeners (socket file, machine link,
  relayed) and the runner's end of each link take 64 streams and hold 16 MB
  of each: about a window goes per round trip, whichever end is the smaller.

A machine whose program is from before layers and whose kernel carries a
Tether before streams has another
kernel build: the server offers it this server's program over the machine
link (`{:run_build, …}`, `Machines.program_differs?/1`), never a bundle, and
until it has taken it, a port of it answers "<machine> needs its update"
(502) and its page says "Updating to …". (No kernel before this build was
ever deployed, so in practice this is a runner from 5d83e59c or later
without a kernel: the same offer.) A runner from before 5d83e59c takes no
builds over its link: its page says it runs an older Loopyard whose ports
cannot open, and to run the command under Set up again on it. The server's
own runner from before streams is replaced as it attaches, once
(`local_runner_streams_test.exs`).

### The wire

A machine's Connection page (`/machines/:id/connection`) is its wire (`LoopyardWeb.MachineWireLive`, a
LiveView of its own inside the page): one line on how its links are
doing (when healthy, how long up and when a round trip last finished),
then for the machine link and the kernel link each whether it is up and
since when, how it is carried (on this Mac through the socket file,
direct from the address Tether sees, or through the relay), how it is
secured (the TLS session's own version and cipher, as Tether read them
when the connection came up, and the Tether revision spoken; on this Mac
"through its socket file: no TLS"), reconnects in the last hour and day
and the last drop, messages waiting against the cast window, and the
round trip (with when a ping was last answered and any waiting for an
answer), bytes each way and messages a minute over the last half hour;
every stream open on the machine link, one row each, of any kind (what
it carries, for which agent, how long, bytes each way, and whether it
waits for room, here or at the machine); and what happened lately, each
change with how long it lasted. Owners and members see the same; nothing
in it lets anyone in. The Machines list says "link unsteady" on a row only
while a link is degraded.

What is measured, and where (`Loopyard.WireWatch`, `LoopyardRunner.WireMeter`,
the same meter at both ends), all of it Tether's own (`Tether.info/1`,
`Tether.streams/1` and its telemetry, since Tether's PR #100; no wire
change, revision 6):

- **Up and down, exactly.** The machine link is up when its runner is
  welcomed (`RunnerLink`), the kernel link when its kernel checks in
  (`Kernels`' `on_change:`); the server monitors that connection's process,
  so its end is a down at once. A new connection taking an old one's place
  (relay to direct) is a move, not a drop.
- **The server's side, every 10 s**: `Tether.info/1` on each connection,
  read from what the connection's process holds: the far end's address
  (`address`, over TCP and TLS: shown for a direct link; through the
  relay it is the relay's loopback hand-over, not shown), the TLS
  session's version and cipher (`tls`), bytes, when last heard, casts not
  acknowledged and the window, the send queue, and Tether's own heartbeat
  ping (every 15 s at each end, there anyway): its round trip (`rtt_ms`),
  since one was last answered (`answered_ms`) and how many wait for an
  answer (`unanswered_pings`).
- **Every stream on the machine link**, from `Tether.streams/1` at the
  same moment: what it was opened with (its kind is the tag of that term,
  so a new kind, the terminal's `{:service, "shell", …}` or a screen,
  is a row with no change here), which side opened it, how long it has
  been open, its own bytes each way, and `credit_wait_ms`: how long a send
  on it has waited for the other side's credit. The same stream has the
  same id at both ends, so the machine's figures for it join the row.
  Nothing carries a stream by hand to count it any more
  (`LoopyardRunner.Forward` and the shell only move bytes;
  `WireMeter.track/2` and its kin are kept as calls that do nothing).
- **Messages handled** and **streams by kind**, from Tether's telemetry
  (`[:tether, :handler, :stop]`, `[:tether, :stream, :open | :close]`,
  which carry the stream's id): the open and closed counts and the bytes
  of those that ended, for "carried and closed since Loopyard started",
  and the rows by kind when a connection cannot list its streams.
- **The machine's side**: its runner adds `"link"` to the vitals report it
  sends every 10 s (its round trip, last answered ping and unanswered
  pings and bytes on the machine link, messages it handled on each link,
  its streams and their waits from `Tether.streams/1`, and the kernel
  link's figures from its last heartbeat, pings included): about 470
  bytes, 610 with a stream open, 4.5 KB with the 32 it carries at most; so
  under 3 KB a minute per machine, 27 KB at the very most, the only thing
  the measuring sends. The server's sampling reads its own processes and
  sends nothing.

A link is **degraded** when for three samples in a row (30 s) one of
these holds, and well again after three in a row with none, so it does
not flap: nothing heard for 35 s (two heartbeats missed); pings going
unanswered at either end, three in a row (`unanswered_pings` 3: one or
two is a busy link), or none answered for 50 s (`answered_ms`; frames
can still arrive while pings wait behind them, which the 35 s rule does
not see); a round trip, at either end, of 1 s or more; a stream waiting
on credit 15 s or more; 80% of the cast window unacknowledged or 4 MB
waiting to be written; three reconnects or more in the last hour
(`Loopyard.WireWatch.Link`, `thresholds/0`). The words say which, as
"3 pings unanswered; last round trip 47 s ago".

Kept in memory, as vitals are: the half hour of samples, the last 40
changes, a day of reconnects and drops; a restart starts again, and a
removed machine is forgotten.

**A machine on the program before** (its kernel's Tether is from before
`Tether.streams/1`; it is offered this server's program, below) runs a
runner whose report has no pings and only the streams its pumps counted.
The server's own figures for its connections are whole all the same (the
server's Tether says them); the machine's side shows what it said, its
pings are not judged, and a connection that cannot list its streams is
shown by kind, as before.

Not measured: a stream's credit itself as a figure on the page (only its
wait); the kernel link's figures at the machine between heartbeats; how
long a connection sat in Tether's backoff before it came up; anything on
the relay's own hops.

**This Tether was a new program for every machine**, the last one that
is: Tether is a layer since (Layers, above). The kernel carried
Tether, and its build fingerprint named Tether's modules
(`Keel.build/1`), so taking this Tether made the kernel's build
`051e6176d00676ab` (main at 3018b1e5) `4fcf296bae10cdab`. Every joined machine is offered the
server's program over its machine link (`{:run_build, …}`), never a
bundle, tries it and comes back on it (One design for updating a
machine, above).

### Terminal

A machine's page has Terminal: an owner opens a real login shell on that
machine in the page (`/machines/:id/terminal`), from anywhere the page
opens, phone included, and `loopyard shell MACHINE` puts the same shell
in a terminal on the server's own Mac. There is no SSH: an authenticated,
encrypted link to every machine already exists, so the shell's bytes ride
it as a Tether stream, `{:service, "shell", id, %{rows:, cols:}}`, and a
new size is a cast on the same link, `{:resize, id, rows, cols}`. Nothing
in either is a pty's own (no signals, no termios): bytes and a size.

**On the machine** (`LoopyardRunner.Abilities`). What a machine offers is
composed, not switched on: a small profile per operating system lists
the way it has of each service (`LoopyardRunner.Systems`): a module
(`LoopyardRunner.Shell.Pty`) or a named port of the machine itself
(`"screen" => {:port, 5900}`, `LoopyardRunner.MachinePort`, below). macOS
has the pty shell and the screen, Linux the pty shell, Windows and any
other none. The runner says what each
service is in its facts ("services"): `available`, `off` (a screen whose
service is off there), `refused` (started with `--no-shell` or
`--no-screen`) or `unsupported`. The server and the pages only read those
words. A runner from before them says nothing, which counts as allowing;
its runner refuses the stream as not understood, said as needing its
update. A Windows way would be ConPTY for the shell and RDP for a screen,
behind the same abilities.

The shell is the machine user's login shell (`$SHELL`, else their entry in
the system's accounts), started as a login shell (its name with a dash,
as login(1) starts it) in `$HOME`, with a login's environment rather than
the runner's, on a real pty. Erlang has no pty, so a small C program does
that part: `loopyard-pty` (`runner/c_src/loopyard_pty.c`), built by
`mix compile` into the runner's `priv` with the C compiler of the machine
that builds Loopyard, and carried like any other file of the runner's. It
speaks length-framed messages with the runner (bytes, a size, how much
output was passed on: at most 256 KB is out at once, so `cat` of a big
file waits on a slow phone instead of piling up). When the stream ends
(the person left, the link dropped, the runner stopped) or the shell
exits, it hangs up the shell's whole session, and kills what is still
there a second later: a background job, `nohup` included, goes with it.
Something that starts a session of its own (tmux) outlives it, as after
ssh. The shell exiting ends the stream with its status.

Because the helper is in the runner's `priv`, it travels in the runner
bundle (a bundle's `lib/<app>/priv`), so this is **a bundle change, not a
new program**: the kernel's build fingerprint names only Keel's and
`:loopyard_kernel`'s modules and the runtime. A bundle's files
are unpacked owner-only and not executable, so the runner runs a private
copy (`~/.loopyard-runner/bin/loopyard-pty-<hash>`, 0700) made from the
checked bytes. A machine's program built without a C compiler has no
helper and says `unsupported`. Switching bundles stops the runner, and an
open terminal with it (the page says the link dropped).

**The machine's say comes first.** `runner start` and `runner install`
take `--no-shell` and `--no-screen` (and `--no-awake`, Stay awake below); Add a machine offers that command as
a quiet choice (the line ends `| bash -s -- --no-shell`). They are kept
with the start's other flags (in the login item's arguments, as `--path`
is), so a restart and an update keep them; the runner refuses the stream
itself, whatever the server asks. Only running the command again on that
Mac changes it. The server's own Mac is started by the server and offers a
shell.

**The gate is the server** (`Loopyard.Terminals`). The runner cannot know
who asked: it carries a shell for whoever the server opens one for. So the
server decides, at open and again whenever a person, a device or a
machine changes: an owner, on a device still theirs (never a member), or
this Mac's command line; the machine exists and its Terminal switch is on
(`Machine.terminal`, on unless an owner turned it off on its page); the
machine offers a shell; fewer than eight are open on it. Turning the
switch off, removing the machine, signing the device out or no longer
being an owner ends an open terminal at once. There is no idle timeout; a
terminal ends 30 s after its page went away without coming back (a
socket that reconnects in time takes the same shell back). The server
restarting does not end one: its process goes without closing the stream
(`Session.terminate/2`), the link drops, and the machine's keeper holds
the shell for two minutes. The page's socket comes back by itself and
joins with the shell's id and the bytes it had (`resume`, `had`), and
`Loopyard.Terminals.take_up/5` asks the gate again and opens the same
shell from that byte, waiting up to a minute for the machine to link. A
restart that brings new files reloads the page; the id and the count are
kept for the tab (sessionStorage), and the page loaded anew is given the
last 1 MiB the shell wrote again (the keeper keeps 4 MiB), which draws
the screen it had. A shell the machine no longer has is said ("no longer
has that shell") and Reconnect opens a new one; a page loaded anew
opens a new one without a word. A socket that fell back to long-poll
while the server was away (the page does that by itself after three
seconds) gets the shell's bytes as base64 (`ob`), since long-poll carries
no binary frame to a page. A machine not linked just now is not a page
without a terminal: its socket says so, with Reconnect. Runners open no
streams, so a machine's key cannot open a shell anywhere, its own machine
included.

**The page's leg** is a socket of its own beside the live socket
(`LoopyardWeb.TerminalSocket`, `/terminal` and `/terminal/secure`),
binary frames both ways, signed in by the page's session cookie and CSRF
token and named for the device, so signing it out closes it. It is the
same origin, so it works through the relay with nothing new there.
xterm.js is vendored (`assets/vendor/xterm`) into its own file,
`terminal.js`, fetched only by the Terminal page's hook. **The command
line's leg** is a socket file in the server's home (`shell.sock`, 0600),
taken only from a process of the user that owns the home (the peer's
credentials); it is what `loopyard open` and `server stop` already
assume: being at this Mac as that user. From another Mac the command
would need a way for a command line to be a signed-in owner's device
(a device key it holds, allowed as a device is), which does not exist yet.

**Written down**: each open, refusal and end goes to the server's log
with the terminal, the machine, who ("Pat (person …, device …)" or "this
Mac's command line") and, at the end, how long and why. Never a byte of
what was typed or shown.

### Screen sharing

A machine's page has Screen: an owner opens that machine's screen in
Apple's Screen Sharing on the Mac they are sitting at, which does its own
sign-in; Loopyard draws no login. It is a light integration, port
forwarding of a sort: the machine's own screen sharing service is a named
port of the machine, carried exactly as an agent's port is, behind
Terminal's gate. Where the person is at no machine here (a phone, a
tablet, a Mac that is not joined) the in-page viewer is the fallback
(`/machines/:id/screen`).

**In Screen Sharing** (`Loopyard.Screens.Forward`,
`LoopyardRunner.ScreenViewer`). Screen Sharing on the person's machine
connects to `127.0.0.1:PORT` there; that machine's runner carries the
connection on its own link (TLS, or the socket file on the server's own
machine) as a stream `{:service, "screen-viewer", id, %{}}`; the server
splices it to the other machine's `"screen"` stream. Nothing in the clear
leaves a machine, and it works through the relay because it rides the
links that are already there. The runner decides the stream by listening
on its loopback only (a port the system picks), opening the system's
viewer (`LoopyardRunner.Opener`, in each profile: macOS `open vnc://…`,
Linux `xdg-open` where there is a desktop, Windows none), taking the
first connection within a minute and closing the listener at once. Only
then does the server open the screen itself (`Screens.open/2`: the same
gate again, the cap, the log, the ends), so a viewer that never connects
never touches the other machine. The server sends only the id. Which
machine the person is at is derived, never set (`Loopyard.Screens.at/2`):
a request from this computer is the server's own machine; otherwise the
one machine whose link comes from the request's address (`seen_at`, as
the server saw the link, direct links only). Through the relay, or where
several machines share an address, the row opens to Open on, a list of
the machines that can show it and In this page. A phone or a tablet
always gets the in-page viewer. The page line says what is happening:
Opening Screen Sharing on this Mac, open, or what went wrong.

**On the machine** (`LoopyardRunner.MachinePort`). A system's profile names
the port: macOS `"screen" => {:port, 5900}`, where Screen Sharing (or
Remote Management) listens while it is on in System Settings, General,
Sharing. Another named port is one more line there. The stream
`{:service, "screen", id, %{}}` is dialled as an agent's port is
(`LoopyardRunner.Ports.dial/1`, loopback only) and pumped by
`LoopyardRunner.Forward`, raw bytes both ways, metered at both ends
(the server's session counts its side too) and shown on the Wire as
"Screen". The server sends only the name: a stream whose params
name anything (a port, a host) is refused as not understood. Whether it
is on is whether something takes a connection there: asked at most once a
minute for the "services" fact (which rides the vitals report every 10 s;
the server changes the fact only when it differs), and again at each open,
so turning Screen Sharing on or off shows without a restart. A stream to
a port nothing listens on is refused `:off`, and the page hears it at once.
Loopyard never tries to turn it on: that needs an administrator at that
Mac, and the page says where the switch is. At most 8 are carried at once
on a machine. Runner code only: **a bundle change, not a new program**.

The bytes are RFB, whatever program speaks it: nothing on the server or
the page is a Mac's. A Linux way would be one line naming its VNC server's
port. Windows' screen would be RDP, another protocol, so another service
and viewer: not designed. Only Screen Sharing's standard mode rides this:
High Performance mode (Apple silicon at both ends, macOS 14 or later) also
needs UDP 5900 to 5902, which a stream does not carry.

**The gate is the server** (`Loopyard.Screens`), Terminal's, asked the same
way (at open, and whenever a person, a device or a machine changes): an
owner on a device still theirs (`Loopyard.Terminals.who/1`); the machine
exists and its Screen switch is on (`Machine.screen`, its own); the machine
does not say `refused` or `unsupported` (`off` is still asked: the machine
looks again); fewer than four open on it. Turning the switch off, removing
the machine, signing the device out or no longer being an owner ends an
open screen at once. No grace for a viewer that goes: its connection is
the RFB session, which cannot be taken back halfway. The stream is opened
as a forwarded port's is (`Loopyard.Ports.stream/2`). Each open, refusal
and end is logged with the screen, the machine, who and, at the end, how
long and why. Never a byte.

**The socket** (`LoopyardWeb.ScreenSocket`, `/screen/secure` over https,
`/screen` over http) is the one entry, a plain WebSocket per screen:
`GET …/websocket?machine=ID&_csrf_token=TOKEN` with the page's session
cookie (Phoenix checks the token against the session; anything else is a
403 before the upgrade). The server's first frame is text,
`{"opened":"NAME"}` or `{"refused":"…"}` then a close; then binary frames
both ways are RFB, raw; the end is `{"ended":"…"}` then a close. A text
frame from the viewer is dropped unread. Same origin as the pages, so it
works through the relay with nothing new there. A native app could speak
it too.

**The page** (`LoopyardWeb.ScreenLive`) is noVNC 1.7.0, vendored unmodified
(`assets/vendor/novnc`, MPL-2.0 core, MIT pako, licence files kept) and
bundled into `screen.js`, a module of its own fetched only by the `Screen`
hook (noVNC awaits at its top level, which only a module can). The hook
hands noVNC the socket less Loopyard's text frames. Fit to the window, a
Keyboard button on a phone, Reconnect; nothing else (no clipboard, no
files, no recording). The machine's own login is asked for in a form with
no LiveView binding and no field names, given to noVNC, and goes only
inside RFB: for Apple's (security type 30, Diffie-Hellman then AES) noVNC
encrypts it before it leaves the page; for classic VNC auth the password
never leaves the page at all. The Machines page's Screen row opens it
(Open, Off on that Mac with where the switch is, Off here, Set up without
it, Not on this system, Not linked), and the Ports page lists each
machine's screen as a port of the machine, "Screen sharing", for owners.

### Stay awake (2026-12-22)

A Mac joined as a machine slept when nobody was at it, dropped off the
network and showed as offline. Now the runner holds it awake while it runs:
the `"awake"` ability (`LoopyardRunner.Awake`), composed per system as
shell and screen are, `{:hold, way}` in the profile. On macOS it holds
`/usr/bin/caffeinate -i -s -w <the VM's pid>` as a child: idle sleep held
off, system sleep held off on mains power, the display free to sleep, no
privileges. Linux is shaped (`systemd-inhibit --what=idle:sleep` around
`tail --pid`, unsupported without systemd) and not run there yet; Windows
says unsupported. It lives in the bundle, not the kernel.

One child at most, started again after a growing pause if it ends. `-w`
ends it with the VM however the VM ends (a restart, `runner uninstall`,
removal, a crash); a bundle switch, which keeps the VM, ends it in the
holder's `terminate/2`, and the next holder ends one noted and left
behind before starting its own. Removal lets go explicitly before the
program halts.

On by default. `Machine.awake` is the server's switch, an owner's, on the
machine's page under This machine ("Stay awake": On, Off, Turned off on
this machine, Not available on this system); it goes to the runner as
`{:set_awake, on}` as it attaches and when it changes, and the runner keeps
the last word in `awake-off` in its folder for a start while the server is
away. `--no-awake` (and Add a machine's "Without staying awake") is the
machine's own say, reported `refused`. A runner from before it says no
"awake" service: no row, nothing sent.

### Keepers: agents run on through a switch (2026-12-21, #145)

Until now an agent's process (Claude Code, `runner acp` with codex-acp
under it, a terminal's shell) was a port of the runner's VM, joined to it
by pipes: when the runner stopped (a bundle switch, which stops the
runner's applications inside the same VM; a new program, which ends the
VM and lets launchd start the program again; a crash) they ended, so a
machine switched only when no process ran there (`idle?/0`, the count of
processes), or when an owner pressed Update now.

**The keeper.** Each long-lived child is held by `loopyard-keeper`
(`runner/c_src/loopyard_keeper.c`), a small C program (about 40 KB, no
VM: an agent costs one more small process, not an Erlang VM), built by
`mix compile` into the runner's `priv` beside `loopyard-pty`, so it
travels in the bundle and is run from a private copy named by its hash
(`~/.loopyard-runner/bin/`). It answers its starter once and lives on in a
session of its own, outside the runner's process group, so the runner
stopping, crashing or being restarted by launchd leaves it and its child
running. It owns the child's stdin and stdout pipes (stderr goes to the
file it always went to), or for a shell the pty. A runner talks to it over
a socket file in `~/.loopyard-runner/keep/` (0700; the file 0600; a
connection only from this user, by the peer's credentials, checked both
ways), one runner at a time: a second is told no.

**Resuming by numbers, both ways.** Output is numbered by byte offset from
the child's first byte. The runner says where to send from, and releases
what it has passed on for good, with a cookie the keeper hands to the next
runner. For an agent, a release is made when the mothership acknowledges
lines (`ack`), at the end of the last of them, and the cookie is that line's
number: a runner that starts again reads the same bytes from the same
offset, cuts them into the same lines and numbers them the same, so the
mothership's `resume` after the link comes back finds exactly what it
asks for, nothing missing and nothing twice. Input lines carry the
mothership's numbers to the keeper, which writes each once, in order, and
says how many it took (`taken`, as before). A shell keeps, besides, the last
4 MiB it already passed on, so a viewer that comes back is given what it
missed from the offset the server last got.

**Bounds, and back-pressure rather than loss.** Output not yet released is
at most 64 MiB for an agent (one line may be 48 MB) and 256 KiB for a
shell. Past it the keeper stops reading, and a child that floods while
nobody passes its output on waits in its write; nothing is dropped. (The
runner's old rule, letting the oldest unacknowledged lines go past 128 MB,
can no longer happen.) Input waiting for the child is at most 16 MiB;
past it the runner waits.

**No orphans.** The keeper forks a guard beside the child that holds one
end of a pipe; if the keeper dies however it dies (`kill -9` included), the
guard reads the end of the pipe and kills the child, every process in its
session and every process below it. An ended child's status is kept until
a runner says it passed it on (at most a day), then the keeper goes. Told
to end, a keeper ends the child (TERM, two seconds, KILL) with its session
and everything below it.

**Versions.** The keeper says its protocol version first (now 1). A running
keeper is the program of the runner that started it, so the runner speaks
every version it lists (`LoopyardRunner.Keeper.versions/0`), and a keeper
change takes effect for agents started after it.

**Composed per system** (`LoopyardRunner.Systems`): macOS and Linux keep
children this way; Windows, and any system without the helper, start them
as ports, as before, and a switch there waits for idle or Update now.

**The runner.** It starts each agent's process through a keeper when its
system has one (`LoopyardRunner.Proc`); vitals, usage and ports find the
process tree under the child as before. When the runner stops for any
reason but an ended process, it lets go of its keepers rather than ending
them. On start, before it dials, it attaches to every keeper in its
folder and takes each back under the same process id, with the line number
and the input count it had; the mothership's `hello` reconcile already
stops a process no live agent of that incarnation answers for, and a
process nothing claims within ten minutes of being linked is ended by the
runner itself. Removing the machine and `runner uninstall` end every
keeper. Registered ports are kept on disk with their process
(`ports.term`), so they are still there after a restart; a connection being
carried at that moment is cut, as a link drop always cut it. A proposal
waiting for a person (an agent's tool call) is held in the runner and is
cut by a restart: a switch waits while one waits.

**The mothership.** Nothing ends an agent on a runner switch: the machine
detaches and attaches again, its agents `resume` as after a link drop, and
an exit seen while the link was down never counts against a harness
(`link_dropped`). A terminal whose stream drops waits up to a minute for
its machine to come back (`Loopyard.Terminals.Session`), and opens the
same shell again from the bytes it had (`from:` beside the size); what is
typed meanwhile, up to 64 KiB, is typed once it is back. The runner keeps
a shell nobody opens again for two minutes, then ends it.

**Switching.** A fetched and checked bundle or program is switched to at
once when every process on the machine is held by a keeper and no
proposal waits for an answer (`LoopyardRunner.Procs.waits/0`, which
both the kernel's `waits/0` and the program's gate ask); otherwise it waits
as before, with Update now, which stops only the processes no keeper
holds. The machine's page says it in one line, "Updating to X, its 2
agents kept running", and says the second half only while a switch goes on
and only for processes a keeper holds (the runner's count as it stops, then
its vitals' `kept`). The first switch onto a bundle with keepers still
waits: the agents running then were started without them.

### Update all machines: drain, switch, pick up (2026-12-23, #153)

A machine that takes a bundle or a coding agent version by itself when
nothing would be cut still does (keepers, `Loopyard.Harnesses`, the
between-turns move of an agent). What that left behind was a machine whose
agents never pause, and no way to say "bring everything up to date now".
`Loopyard.Updates` is that way: one pass over the machines
(`Loopyard.Pass`, a small pure state machine), one machine at a time, each
taken through three steps (`Loopyard.Updates.Machine`).

1. **Drain.** Only the agents that must start again are held still
   (`Machine.plan/1`; "Whom it stops", below; `Loopyard.Agents.pause/3`,
   all of it in `Loopyard.Agents.Pause`, which the agent's server only
   carries out). Nothing new starts in them, and what is going is let
   finish before anything is cut. A working agent's turn is
   given a while to finish by itself (`:update_finish_ms`, three minutes),
   sub-agents and all; a turn that ends in that time is never interrupted,
   and the agent is stopped between turns with nothing said to it. What a
   turn left going in the background, or what goes on between turns, gets
   its own while (`:update_wind_ms`, a minute). Only when the time runs
   out is the agent interrupted, asked for a note of where it is
   (`Handoff.update_drain_prompt/0`: the same agent carries on after, on
   the same account) and stopped. **Stop now**, on the Machines page and
   the machine's own while the row says "Letting 2 agents finish their
   turns", skips the wait (`Loopyard.Updates.stop_now/0`,
   `Pause.hurry/2`). One between turns with nothing going is stopped. One
   waiting on the person (a question, an approval) is left exactly as it
   is, process and card, also when it came to wait while its turn was let
   finish. Each wait is bounded (`:update_interrupt_ms` 20 s,
   `:update_drain_ms` 3 min, `:update_stop_ms` 20 s): an agent that has
   not settled is stopped as it is, and its record says so. From the
   first moment no turn starts: what the person writes is kept in the
   durable queue ("Sent after the update"). An update given up on while a
   turn is still being let finish leaves that turn alone.
2. **Switch.** The machine is told to take what waits for it, with the
   mechanisms that were there: its own machine's program
   (`LocalRunner.replace_now/0`), a bundle over the kernel link
   (`KernelLink.now/1`), a program over the machine link (`run_build`
   `:now`; `:retry` first after it went back, by hand only), and the
   named coding agent versions (`Harnesses.attached/1`). **Proven** once
   its runner is attached on what this server offers and each named
   coding agent version is there and answers its version command (the
   runner's `"runs"` in its tools report, `LoopyardRunner.Tools.runs/0`;
   a runner from before it says nothing, and being there is the proof).
   Bounded (`:update_switch_ms`, 10 min).
3. **Pick up.** Each held agent starts again resuming its session, on the
   version every machine runs, is told in one line that the update is done
   (`Handoff.update_continue_prompt/4`), with what was stopped in its
   background and how to have it go on where its kind can, and then gets
   what the person wrote meanwhile, in order.

**Whom it stops (2026-12-24, #154).** An agent is stopped when its coding
agent's version changes, or when the switch would end its process: the
runner's software changes and no keeper holds the process, or the keeper
holding it speaks a version the new runner does not. Every other agent
goes on, in its turn, with its process. A vitals row says which keeper
holds a process (`"keeper"`, its version; additive, runner code). So a
new bundle or program stops nobody, and Update all machines on machines
that are up to date does nothing. Before this a press stopped every agent
on a machine that was behind on anything, and that is most likely what
stopped an agent on 2026-12-23 some minutes after a roll that had cut
nothing: nothing was recorded, so it could not be proved. The question
asked before an update names each agent it stops and what goes with it
("It stops api, with its sub-agent "Look around", running for 2 min. It
carries on after. 2 others go on."), and so does the machine's page.

**Work in the background.** An update that begins by itself waits for the
sub-agents and commands of the agents it would stop, for up to
`:update_work_ms` (30 min) since it first waited for that machine. By
hand it does not wait that long: the question said what it stops. What
was cut is told to the agent as it is picked up, and a kind that can have
a sub-agent go on says how (`resume/1` of `Loopyard.Inference.Tasks`;
Claude Code by SendMessage to the agent's id, Codex has no way).

**What was done** (`Loopyard.Updates.History`, `updates-history.json`,
the last 50 passes): who or what began each pass, and per machine each
step with its times, its result and, of a drain, every agent, stopped or
not, and why. One info line in the server's log per step. The last five
are on the machine's page, under Updates. The line in a stopped agent's
conversation says what for ("Stopped for an update of Claude Code to
2.1.357.").

**Behind** says since when and what it waits on ("Behind: Claude Code
2.1.357, for 25 hours. Waiting for a sub-agent of api, running for 2
min"). A machine behind for a day is said once in the log, and to owners
on Home, a line that opens the machine, until it is up to date. There is
no push notification for it: Loopyard has none of its own to send yet.

The pass takes this server's own machine first, then the others as they
joined. A machine already up to date is not touched. One not linked is
passed over and catches up when it links, also after the pass is done. One
where the switch would cut what an agent waits on a person for (an
approval its runner holds, or a process no keeper holds) is passed over
untouched and says so. A machine that goes back, does not come back in
time, or has a named version that could not be fetched or does not run,
**stops the pass**: its agents are picked up where they are, machines
already moved stay, the rest are never drained, and the Machines page says
where it stopped and why. Whatever happens, no agent is left held
(`Machine.release/1` when a pass ends and when the server starts).

**When.** By hand: Update all machines on the Software page (from Machines), and Update
(Try again after it went back) on a machine's own page: the one action,
which replaced Update now. By itself: a machine behind for longer than
`:update_after_ms` (a day) is taken at the next moment none of its agents
is mid-turn; never mid-turn without the hand, not for a machine that went
back, and not for a day after a pass that began by itself stopped.

When only a coding agent's version changes (the runner stays), agents
already on it are left alone. A process started for the pick up that ends
before it is up (the version does not run there) ends the hold all the
same: what ends an agent is as ever, and what it was to be told waits for
its next start.

**Kept on disk** (`updates.json`: the pass, and since when each machine
has been behind; a held agent in its own record, `paused`): a server
started again mid-pass goes on with the same machine at the same step,
and asks once more what it had asked (each step is safe to ask twice).

**The Machines page** (`LoopyardWeb.UpdateLine`): per machine one line (Up
to date / Behind: what, for how long / Letting 2 agents finish their
turns / Draining 2 agents / Switching /
Picking up / Went back from what, and why), the software's own line while it is on the
move, and one line for the pass ("Updating Mac mini, 1 of 3 done",
"Stopped at Mac mini: why. 1 of 3 up to date; the rest were not touched").

**On the wire.** Nothing new is sent. A runner's tools report gains
`"runs"` (additive: a map key a server from before ignores, and a runner
from before does not send): program => version => whether it answered its
version command, with every program that can be asked named even with
nothing under it, so a version that is there and not yet spoken for is
waited on rather than taken as proven (found in the real run: what a
runner said of the version before is no proof of the next). A version
that did not answer is asked again after ten minutes, or as soon as the
server names its versions again, which Try again does, waiting
`:update_retry_grace_ms` for the fresh answer. The real run is
`docs/testing-machine-links.md`, I. It is runner code, so it travels as a bundle:
no new program, no change to the kernel, Keel or Tether.

**The runner's own code goes the same way.** A deploy's runner code (a
bundle, or a new program for a machine without a kernel) is not taken by
every machine as it attaches: each offer asks `Updates.may_take?/1`
(`Loopyard.KernelLink`'s `offer:`, `Machines.offer_on_attach/4`,
`LocalRunner.follow_build/1`), and a machine is cleared one at a time by
a pass of its own (`by: :roll`), which starts by itself
`:update_roll_settle_ms` (20 s) after the server did, with no button:
keepers hold every process, so nothing is drained and no turn is cut. A
machine with a process no keeper holds, or an approval its runner holds,
is not cleared until that is over (the roll waits and looks every two
seconds). The order is the pass's: this server's own machine first, then
the others as they joined. A machine is proven before the next is
cleared: attached on the new build, nothing gone back, its agents online,
and none of them noted as lost since the switch (`Machine.rolled/2`). A
machine not linked is passed over, and takes the build when it attaches
once the roll has reached it or is done. A machine that goes back **stops
the roll**: the rest keep the code they have (they are never cleared for
that build), the Machines page says where it stopped and why, and Try
again on that machine's page, or the next deploy (another build is
another roll: `Machine.offer_key/0`), starts it again. What is cleared is
kept in `updates.json` (`key`, `cleared`, `roll_stopped`), so a server
restarted mid-roll goes on where it was. `config :loopyard, update_roll:
false` (the test config) lets every machine take the build as it
attaches, as before.

Not done here: an approval a runner holds is still cut by a runner stop,
which is why such a machine is passed over rather than switched (#151).
Codex has no version command of its own bridge beyond `--version`: a
version counts as running when `codex-acp --version` and the `codex`
beside it both answer (`LoopyardRunner.Tools.Codex.runs?/1`), which does
not prove a turn works.

### The server takes new code without dropping its links (2026-12-24, #156)

Until now every deploy ended the server and started it again: every
machine link, kernel link, terminal, screen, forwarded connection and page
dropped and was made again, several times a day. Most deploys change
ordinary modules, which a running VM can take in place.

**Decided: load the changed modules into the running server** (a), not a
kernel for the server (b). A machine's kernel can swap its whole bundle
because it holds nothing the bundle needs: keepers hold the agents. The
server's listeners, links and streams are Tether's and Bandit's processes,
and what they hand to is ordinary Loopyard code; a kernel that owned them
would have to own Tether, TLS, the identity rules and the streams' windows,
and pass each message over a boundary that does not exist now. That is a
rewrite of the server to avoid a restart that is needed only when those
very parts change. The VM already swaps modules under processes that keep
their connections. It lives in the server (`lib/loopyard/deploy/`) and not
in Keel: any change to a Keel module is a new kernel for every machine.

**A deploy finds out by itself which kind it is.** `mix package` writes
`releases/<vsn>/deploy.json` (`Loopyard.Deploy.Manifest`) into every build:
the runtime, each dependency, the config, the server's supervision tree,
each of our modules (its code, how it starts, its struct's fields, its
state version), and the home's format with its migrate steps. The running
server compares its own with the new one's and with what is alive in it
(`Loopyard.Deploy.Plan`, a pure function), and answers *hot*, or *restart*
with the reasons in words. Anything it cannot tell is a restart.

What **always restarts**, and how it is seen:

| what changed | seen by |
|---|---|
| Erlang, Elixir, or a native library of theirs | versions, and the files' hashes |
| a dependency (Tether, Bandit, Phoenix, Hyperkit...) | the hash of its source, with the toolchain and config |
| config read at boot | `sys.config`, per application |
| the supervision tree, or a socket of the endpoint | the child specs, worked out when packing |
| the code that starts the server, or holds its ports (`Loopyard.Application`, `PortLock`), or that judges a deploy (`Loopyard.Deploy.*`), or the boot layer (`Keel`, `LoopyardKernel`) | those modules' code |
| how the launcher starts the VM, or what macOS lets it do | that part of `rel/launcher.sh`, and the entitlements |
| an application added, removed or declared otherwise | its `.app` |
| a long-lived process that starts differently (`init/1` and what it calls), without a new state version | that code's hash |
| a long-lived process with no state version | the process is alive and its module says none |
| state that changed with no conversion | state versions; live terms holding a struct whose fields changed |
| a home format older than the running one, a migrate step touching more than 64 MB, or files a process keeps in memory without a conversion there | the format and its steps |

The link and runner layers are not in this list: to the server they are
files it cuts and offers, and a few functions, so a build that changes only
them is hot, and the machines take it in turns.

Dependencies are compared by source, not by compiled code: compiling the
same Jason, Mint, Plug or Phoenix twice gives different bytes (literal maps
come out in another order), and deploys come from many worktrees. Our own
modules are compared by their expanded code with line numbers and the
build's folder taken out.

**State.** A process that outlives a deploy has a **state version**:

```elixir
use Loopyard.StateVersion, version: 2, keys: [:relay, :links, :seen], converts: [1]

# from state version 1, and back to it
def code_change(1, state, _), do: {:ok, Map.put(state, :seen, %{})}
def code_change({:down, 1}, state, _kept), do: {:ok, Map.delete(state, :seen)}
```

The module of a handler or a socket (`handler: true`: it keeps its things in
Tether's or Phoenix's process) has a version too, and no conversion: a new
version of it restarts.

`keys` is the state's shape; a test holds every process of a running server
to it, so a shape cannot change without the version. A map kept under a key
only for a while (an agent's move, its pause) says its own keys too
(`inner: [move: [...]]`), and the tests that move and pause agents look at
the states while they do (`Loopyard.Shapes`). `code_change/3` is
OTP's own: the process is suspended, the new code loaded, its state
converted, and it is resumed. Going back converts what it holds *by then*
to the old shape, so nothing that happened in between is lost; it is also
given the copy kept from before (`kept`), for what the new shape dropped.
Every conversion is first rehearsed on copies in the new program's own
VM, beside the server, so one that raises is found before anything is
loaded. One that raises only in the server finds every process still
suspended: the kept copies go back in exactly, the old code is loaded, and
nothing happened.

**The home's files** keep their one way: `Loopyard.Format`, a number and
its **migrate steps**. A step may now say which files it `touches/0`, how
to `undo/1` itself, and which processes keep those files in memory
(`kept_by/0`). Before the steps run, a **snapshot** of what they touch is
taken (`<home>/snapshot`, one at a time, at most 2 GB). A deploy migrates
in one way whichever path it takes: *the new program* runs the steps
(`Loopyard.Format.upgrade/1`), at its own start when it restarts, or
beside the running server, which holds its writes still meanwhile, when it
is taken hot. Until the new code has proven itself the snapshot is on
trial. Going back runs each step's `undo/1`, or, for a step without one,
the snapshot is **restored** and what the new code had written is kept
beside it. A step cut short (a crash) is restored and run again from the
start. An older build that finds a snapshot on trial by a newer one
restores it by itself, so the restart path goes back too.

**Three places, the same words.** State version, migrate step, snapshot and
restored mean the same everywhere, but there are three kinds of state, each
with one owner, and none reads or writes another's:

| state | whose | version | migrated by | going back |
|---|---|---|---|---|
| the server's running processes | `Loopyard.StateVersion` | the module's `version:` | the deploy, with `code_change/3` | converted down, or the kept copy |
| the files in the server's home | `Loopyard.Format`, `Loopyard.Snapshot` | the home's one number | the new program | `undo/1`, or the snapshot restored |
| a machine's files in its runner's folder | `Keel.State` | one per name, in a layer's manifest | the machine's boot layer | the snapshot restored |

They stay apart because they are decided in different places at different
times: a machine takes its layers when it can, often long after the server
took the build, and goes back by itself with nobody to ask. The server's own
machine keeps its files in the server's home, under `runner/`; no step of
`Loopyard.Format` touches that folder (a test holds them to it), and a
snapshot of the home never has it in. The order is fixed: machines are
offered a build's layers only once the server called that build good, so a
deploy gone back from never leaves a machine ahead. A rollback *later* can:
a machine whose layers migrated a file refuses the older layers that do not
read it (there is no migrating down there), keeps the stack it has, and says
why on its line.

**Taking it** (`Loopyard.Deploy`):

1. *Ready.* Our applications are copied from the new build to
   `<home>/taken/<build>` (the program's own unpacked folder is cleaned up
   by later ones). Every one of our modules is loaded, so none is loaded
   later from the wrong build. Old code left from the deploy before is
   purged with `:code.soft_purge`; what still runs it is waited for (30 s),
   never killed, and named if it does not let go: then it is a restart.
2. *Switch.* The processes that convert are suspended, their states kept,
   the migrate steps run, all changed modules replaced **at once**
   (`:code.finish_loading`, all or none, so there is no order between them
   to get wrong), states converted, everything resumed.
3. *Trial*, ten seconds. The self-check asks the server over HTTP, looks
   that every process of the tree is the one it was, that each answers, and
   that no link dropped. Any crash in our code is a failure, and so is a
   link's own handler that raised (Tether answers for it and the link goes
   on; it is heard through Tether's telemetry). A long-lived
   process whose callback raises does not crash: it is held where it is,
   with its state and the message as they were, and once the old code is
   back it handles that same message with it. (What the callback had
   already sent or written before it raised happens twice.)
4. *Good*: the new program takes the installed one's place, the server
   says its new build, and the machines are offered the new runner code in
   turns as after any deploy. *Not good*: the old code is loaded back, the
   states and files with it, and the deploy says why. If going back does
   not work either, the program on disk is still the old one, and the
   deploy starts that.

**Pages** hold templates and closures of the old code, so each is mounted
again over the connection it has (a second; what was typed stays), and
loaded again if the stylesheet or script changed (`LoopyardWeb.Fresh`), as
after a restart. A terminal's and a screen's bytes are on sockets of their
own and do not notice.

**How it is asked.** `bin/live deploy` keeps the build as before, then runs
the new program as `loopyard server take`. That connects to `deploy.sock`
in the home (0600, and only the user Loopyard runs as is answered, asked of
the system) and says where it is unpacked; the server does the rest, and
the exit status says what became of it: 0 taken; 10 it needs a restart,
with the reasons, and `bin/live` does today's restart; 11 gone back from,
and nothing was cut; 12 the server is not well, and `bin/live` starts the
build before; anything else, the server could not be asked (it is not
running, or older than this), and it is a restart. A server with pages
open can take half a minute to stop, and its home is in use until then:
`bin/live` waits for its process to end before it goes on. Rollback is
always a restart: with the server stopped, the newer program runs `server undo --to
N` for the format the older one reads (`server format`).

**Said on the page** (`LoopyardWeb.DeployLine`, on Home and Machines): one
line for a day, "Loopyard was updated without a restart. Its migrate step
ran.", or that it restarted and why, or that an update was undone (by
itself or by a rollback) and why, and that what its migrate step changed is
restored.
An exception's own words are shown only when they were written for a
person: a `KeyError` quotes the state it was raised over, and that is for
the log.

**The machine next to it.** The server's own runner is replaced only when
its code, its kernel or its Erlang changed (`LocalRunner.outdated?/1`), not
because the program has a new number, so a deploy of server code leaves
that link alone too. For that the same runner must be the same layers
whoever cuts them: `Keel.Bundle` (`keel/mothership`) writes what Elixir's compiler keeps in a
consolidated protocol in a fixed order, where it came out in the order that
VM had made its atoms.

**Lines are never let go of unseen.** A runner that links again is asked to
go on from the last line the server holds. A line printed before that
question reached the process went ahead, and was acknowledged for the ones
before it, which were then lost (five lines of a stand-in agent, found by
the run below, and again by a program update on a real machine). Now the
server does not take a line ahead of missing ones: it asks for them again
and passes over what comes until they do, and takes a line alone only when
the runner no longer has those before it (`ahead/3` in
`Loopyard.Agents.Server`). It is the server's to do, so it is right with
every runner there is, however old.

**A move under way** (`Loopyard.Moves`) goes on across a hot deploy: its
folder passes through two processes of the server that stay in the code they
started with, on links that are not cut. A second deploy that changes that
code while the same move still sends waits half a minute for it and then
restarts, and a restart puts the move back, as it always did.

New runner code would cut a move off as well, so a machine does not take it
while an agent is on its way to or from it: the server does not give it its
turn (`Loopyard.Updates.Machine`, "Waiting for the move of shop"), and a
runner that was told already counts a pack it carries
(`LoopyardRunner.Pack.under_way/0`) as something it would cut.

**Copies on disk** are tidied ten minutes after a build was taken, hot or
at a start (`LoopyardRunner.Programs`). The copy this VM was started from
stays as long as it runs, though the server is another build by then.

**What stays honest.** A shape nested inside a state that is neither a
struct nor said with `inner:` is the author's to version. A
migrate step's own effects outside the home are not undone. A page that is
mounted again keeps what LiveView recovers (a form's fields), not what only
its process held. Code that only runs at boot is taken at the next start.
Our loops and forwarded connections move to the new code within two
seconds, also while they wait for someone slow: a page that went away, a
paused download, a shell that does not read (`Loop.hand/2`, `Loop.ask/3`).
What still holds the code it began with is an upgraded connection (a
WebSocket to a dev server) whose visitor does not read, someone listening
to the sound, and an agent's move. One deploy goes through beside them. A
second that changes the same modules waits half a minute, then restarts,
and says so; and one that has to go back from those same modules restarts
into the build before. A runner with new code is still offered it in
turns, and its machine's link is made again as it switches. The launchd
side of a restart is unchanged, and is run only by tests with a stand-in.

**Run for real** (`docs/testing-machine-links.md`, K): packed builds given
through `bin/live` to a throwaway server with two real runners, a terminal
running `top` on each, and a stand-in agent mid-turn on each, saying a
numbered line every half second.

| deploy | what became of it | time |
|---|---|---|
| a page, a context, a callback and 16 more modules, under a 3 GB download over a machine's link | hot; the download whole, no link made again, no line missing, the longest wait for one 0.55 s | 10.7 s |
| ten of those in a row | hot; 1,224 to 1,229 processes, 132 to 142 MB, no old code, the same atoms | 10.5 to 10.9 s each |
| a process's state and a file's format, both with a conversion | hot; both converted; a rollback put both back | 10.7 to 11.2 s |
| the same, and a page that answers 500 | gone back from; the file and the state as they were | 6.4 s in all |
| the same, and a conversion that raises | found in rehearsal: nothing was loaded, the file restored | 4.3 s in all |
| a callback of the agents that raises; a link's handler that raises; a page that answers 500 | gone back from, nothing lost | 6 s in all, 21 s at the highest load |
| other runner code | hot; the machine swaps that one layer in its turn, its kernel link stays up | 11.7 s |
| in the middle of an agent's move, 3 GB on its way | hot; the move goes on and arrives whole; machines take new runner code after it | 10.8 to 11.1 s |
| a dependency and the supervision tree | restart, with both named | 17.8 s in all |
| the migrate step at a restart, then killed before it was good | the older build restored the files as it started | |

Ten seconds of each are the trial. On this Mac at a load over 300 a hot
one took up to 30 s.

### Alerts (2026-12-30)

An agent that has stopped, and that a person can get going again, is said on
their phone. Nothing else is: a limit with nowhere to move, a short
disconnection and an update put themselves right.

`Loopyard.Alerts` looks at how everything stands (`Alerts.World`) as it
changes. Four parts know nothing of each other's work:

- **Rules** (`Alerts.Rules.*`), one small module for each kind: what is so
  now, from a map. A question or an approval, an account signed out, an error,
  a limit another account could take over, a machine offline, a disk nearly
  full, something long finished. A new kind is one more module in
  `Alerts.rules/0`.
- **The policy** (`Alerts.Policy`): who, and whether now. Every switch is
  there: `choices/3` lists the choices that apply, the narrowest first, and
  the first that says yes or no decides. A person's by kind today
  (`Person.alerts`); one for an agent is one more line. It goes to whoever
  last spoke to the agent (`Agent.spoke`), after a wait, and not while they
  are using its page (`Alerts.seen/2`: used, not only left open).
- **The ledger** (`Alerts.Ledger`, `alerts.json`): each problem told once,
  and withdrawn when over. An agent not heard from yet after a restart is not
  one that was answered.
- **The delivery** (`Alerts.Delivery`): `Alerts.Push` seals the words with a
  key the phone made and gave to this server alone, signs the request with
  the server's key, and hands it to a sender, which has Apple show it. Neither
  can read it. The sender is not in this repository.

A mistake in a rule is a line in the log: alerts never end the server.

### Not built yet

The relay path has run only in tests, against the relayed listener, not
through a running relay. Nothing has run under the real login service on
a second Mac: a shell loop stood in for launchd, and a scratch home on
this Mac for the second Mac (`docs/testing-machine-links.md`, F is the
owner's list). No telemetry events (the host gets `on_event:`). Keel is
not yet its own repository.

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
| `--effort <low\|medium\|high\|xhigh\|max>` starts a session at that effort; `apply_flag_settings` with `{"settings": {"effortLevel": level}}` changes it mid-session (null puts the default back); `get_settings` answers `applied.effort`, the level in force | observed, 2.1.329, no message sent |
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
| `background_tasks_changed` carries the whole list of what is still running in the background, each time it changes | observed; this is how Loopyard knows a quiet process is not idle |
| Stopping the CLI stops its background commands (`task_notification` `stopped`, `task_updated` `killed`). The resumed process then reports "Background shell command didn't finish before the previous session ended" and closes an empty turn of its own; it does not start the work again | observed |
| `rate_limit_info` also says whether extra usage is on (`overageStatus`, `overageDisabledReason: out_of_credits`, `isUsingOverage`) and may carry a second window (`seven_day_overage_included`) | observed on the second account |
| The model list and the default model differ by sign-in: "default" was Sonnet 5.5 on one account and Opus 5.5 on the other | observed; the second account also had its own config directory in that run, so which of the two decides was not separated |
| A session written by Sonnet 5.5 on one account, with a signed thinking block, was resumed by Opus 5.5 on another account | observed |
| `initialize` reports where the token came from by name (`tokenSource: CLAUDE_CODE_OAUTH_TOKEN`), never its value | observed; the value was searched for in the record and logs and not found |
| The permission mode is whatever the machine's Claude settings say (`bypassPermissions` on this Mac); Loopyard does not set it | observed |
| An Erlang port reports a process's exit only once every holder of its stdout has closed it, so a background child hides its parent's death | observed; the runner watches the process itself |
| Moving a working agent: from the interrupt to continuing on the other account took about 5 s, of which Claude's 1,000-character note took 3.4 s | observed once |
| A folder Claude has never worked in is not asked about. The "do you trust this folder" question belongs to Claude Code's terminal screen; in the mode Loopyard uses there is none, and the process starts working at once | observed in three new folders. Choosing the folder when making the agent is the act of trust |
| "Claude's default" is not one model: two agents made minutes apart on the same account got Opus 5.5 and Sonnet 5.5 | observed; the CLI decides, Loopyard shows which |
| macOS decides whether a process may look at the screen by the app held responsible for it, and a detached runner is still the responsibility of whatever started the mothership (here the app whose shell ran `mix phx.server`). Without the permission `screencapture` fails with "could not create image from display"; asking whether it is allowed does not prompt | observed (`CGPreflightScreenCaptureAccess`, `responsibility_get_pid_responsible_for_pid`) |
| `xcrun simctl io <device> screenshot` needs no such permission, and neither does an app drawing its own window into a file | observed |
| A program that makes itself a daemon (the Rails server did, started "in the background" with a pid file) leaves the process tree at once and is not stopped when the agent's process is | observed; it had to be stopped by hand |
| Burrito's repository is archived (read-only) | observed 2026-12-02 through GitHub's API; version 1.6.0 from July 2026 is still on Hex |
| The packed file is 11.9 MB and unpacks to 32 MB. A short command (`loopyard version`) took 0.7, 1.5 and 2.0 s loading code when first used, against 2.0, 4.1 and 6.8 s loading all of it first | observed, three alternating runs while this Mac was under very heavy load from other work; it now loads on first use |
| Erlang from Homebrew links its crypto library to Homebrew's own OpenSSL. Packing now puts that library (`libcrypto.3.dylib`, 4.9 MB) beside `crypto.so`, points `crypto.so` at it and signs both again with no identity; nothing in the packed file names Homebrew afterwards, and the file is 14.3 MB | observed (`otool -L` on every binary in the release; the running program had its own copy open) |
| On a Mac that has Homebrew's OpenSSL, that OpenSSL's optional "legacy" module (old ciphers) is still found at its built-in address and brings Homebrew's copy in beside ours; on a Mac without it the module is absent. Nothing here uses those ciphers | observed (`lsof` on the running program; `otool -L` on `legacy.dylib`) |
| A line can be read without showing it by putting the terminal in raw mode (`shell:start_interactive({noshell, raw})`), which works only when `TERM` is set; `io:get_password` does not work under `-noshell` | observed on OTP 29 |
| `-n, --name <name>` names the session for other sessions on the machine: an idle headless process started with it was listed by `ListAgents` under exactly that name (CLI 2.1.346), and it is accepted together with `--resume`. Loopyard passes the agent's name and its id, `Design (rzhu5e2akq)`: the id is the same after a restart or a rename and is no other agent's on any Loopyard on the machine, and the hand-off card reads it back to say the agent's name as it is now | observed, no turn spent |
| `--mcp-config=<json>` takes `{"mcpServers": {name: {"type": "stdio", "command", "args", "env"}}}`; a wrong key is refused before anything starts ("Missing \"mcpServers\""). CLI 2.1.329 started the runner's MCP mode from it, completed the handshake (protocol 2025-11-25) and ended it with SIGINT | observed 2026-12-04 with a throwaway config directory and no sign-in, so no turn ran and nothing was billed |
| The exact shapes of the control protocol | not in the public docs; taken from runs and the Agent SDK's type definitions, so treat as version-dependent |

### Resume across accounts

A short session was created on one subscription account (token in the
environment, default config directory). Its transcript was then resumed by a
second, separately signed-in subscription account. The second account answered
from the earlier conversation. The two accounts reported different weekly limit
windows (different utilisation and reset times), so they were distinct. The
transcript contained a signed thinking block, which was accepted.

Through the product itself, with one sign-in under two names, one session was
carried across four processes: a restart of runner and mothership, a move in
the middle of a tool call, and a move while idle.

Then with two different accounts (weekly windows at 74% and 26%), in a second
instance on its own port and state directory, driven through the pages at
375 px. One session, five processes, no error and no rebuild from the record:

| Move | How it found the agent | What happened |
|---|---|---|
| first → second | between turns, a command running in the background | Moved, and nothing went on: the command died with the old process and nobody told Claude. **This was a bug**; see the decision "Between turns is not idle". The model was changed from Sonnet to Opus for this move. On the second account Claude still knew a code word given on the first. |
| second → first | between turns, a command running in the background (after the fix) | The note in the chat names the command that was stopped. Claude was told 0.9 s after the new process started, started the command again, waited for it and finished the task. |
| first → second, "Move now" | in the middle of a foreground command | Old process gone at once, new one up 0.2 s later, told to continue at 1.1 s. Claude checked the file, saw the step had not happened and ran it again. |
| second → first, with a note | in the middle of a foreground command | Interrupted, wrote a handoff note (what was asked, what was finished, the exact next step) in 6.5 s, continued on the first account at 7.7 s and finished. |

The second account had no token: it exists on this Mac only as a signed-in
Claude config directory. For the eval, a short script stood between the
runner and `claude`. For that account it ran `claude` with that directory
instead of a token and copied the session's transcript in and out of it, which
is where the transcript already is when both accounts are tokens. Everything
else was the product as it is. The script is not in the repository.

Not yet tested: the second account through its own token, long sessions, and
Fable on both ends.

### Continuing an agent on another machine

An agent moves to another machine as one thing: its working folder, whole
and as it is (`.git`, uncommitted work, ignored files, dependency and build
folders), with its coding agent's session record and the files attached to
it in Loopyard. Nothing goes through git or any server: the old machine's
runner packs the folder into a stream, the mothership passes it on, the new
machine's runner unpacks it (`LoopyardRunner.Pack`, `Loopyard.Moves`). Both
streams are Tether streams on the machine links that are already there,
opened by the mothership; the pack is never whole in memory or on the
mothership's disk, and a slow reader slows the sender.

The pack is Loopyard's own framed format, deflated
(`LoopyardRunner.Pack.Format`). A list comes first: every folder, link and
file with its mode, time, size and SHA-256. The new machine answers with
what it has of that already, and the bytes of the other files follow. The
list is made with up to four files hashed at once, and says how much it has
read; a file is read again as it is sent, which is what notices one that
changed meanwhile. What does not get smaller is not deflated: one stream,
switched between level 1 and stored blocks as the last megabyte came out
(`LoopyardRunner.Pack.Sender`). It
keeps modes (the folder's own too, said by the old machine as it is
measured), times, links (as links, never followed; one that points
outside the folder is not made and is named) and empty folders. It does not
keep owners, extended attributes or hard links (each arrives as a file of
its own); sockets and pipes are left out and named. The file system is
reached through a small driver (`LoopyardRunner.Pack.Driver`): one for macOS
and Linux, and one for Windows that says it cannot yet, with what differs
there.

It is all or nothing. The new machine writes into a folder beside where it
will go (`.loopyard-arriving-<part>`). Each file is hashed as it is written
and must be the listed one; then everything on the list is looked at where
it lies (kind, size, mode) and there may be nothing else; and once more,
right before it is renamed into place in one step, nothing may have changed
since. It never writes over a folder that holds something: the summary says
so first and offers another path. The folder on the old machine is not
touched until the agent has started on the new one, and for a day after. A file that is not what was
listed when its turn comes stops the move, naming it: the copy would be of
something that never was.

The agent's page shows the figures of all parts together (the folder, files
beside it, attached files, the session's record), and one time for the whole
move: packing, sending and unpacking happen at once, so a time for each
would add up to more than it took. How fast it goes is how fast the figure
beside it went up over the last ten seconds (`Loopyard.Moves.Rate`), and
the time left is worked out from that. Whatever is waited for says until when,
counted down, and what follows: the agent's turn has three minutes to end by
itself, then it is interrupted and asked to note where it is.

A move goes on by itself when a link drops, or a runner, a machine or this
server stops. There is one way of doing that: the same thing again from the
top. The old machine lists the folder afresh, the new one makes the
arriving folder agree with the list (what is not on it goes, and every file
there is read and hashed before it counts as had, whatever wrote it), and
only the rest is sent. So nothing is kept of how far a move had got, a file
half written as the power went is simply sent again, and what changed on
the old machine meanwhile arrives as it is now. What is sent again is what
was on its way, and the file it was in. Only a file of 8 MB or more is gone
on with inside, from the bytes that lie there, if it still begins with
them. Measured: a 100 MB file cut at 80 % took 183 MB to arrive with whole
files only, and 101 MB this way; and with whole files only, one that takes
longer than the link ever holds would never arrive.

The rules of that:

| | |
|---|---|
| How long it waits | Ten minutes from the drop, and again from the next one if more had arrived by then, so a runner that ends at the same file each time does not go on for ever. The step that waits says "Waiting for studio. It goes on from here by itself.", with Cancel. |
| After that | It is put back: the agent goes on where it was (as soon as that machine is there, if that was the one away), nothing is in place, and what arrived stays for a day. The same move made again to that machine has the same id (`moves/left.json`), so it too sends only the rest; the summary says how much is there already, and counts it as room. |
| Cancel | Works in every stage until the agent has started on the new machine, and at once: the process that carries is stopped and the agent goes on where it was, while the new machine takes everything away, what an earlier try left included. A machine that is away is told when it is back, and one that did not answer is asked again every minute (`moves/owed.json`; what it is told once a move is over is owed the same way, `moves/told.json`). |
| It does not start there | A start that fails, a coding agent that ends as it starts, or ten minutes without one: put back like a cancelled one, with what the agent's record said before. |
| Another machine chosen | What the first try left is taken away there. |
| The disk fills | Everything of the move is taken away at once: a full disk is worse than sending again. So is all of it when nothing had arrived yet, or when someone took the arriving folder away. |
| The new machine is removed | Its runner takes everything away before it stops. |
| What is kept, and how long | A day after anything of the move last came. A runner looks as it starts and once an hour (`Pack.sweep/1`). |
| This server restarts | A move whose agent had been told to stop goes on, one that waited for an update still waits, and one that was starting on the new machine goes on starting. The plan is on disk already (`moves/<agent>.json`); with it goes what is needed to start the agent again (whether it was at work, what was cut short, its steps so far) and what its record said before. One still finishing up is said not to have happened, and an agent that had been interrupted or asked for its note is told so. |

Every stage a move can be in is named in one place, `Loopyard.Moves.Stage`:
what the page says of it, what Cancel does, how long it may last, what
happens when that is over, what a restart does with it, and which stages may
follow. `Loopyard.Agents.Server` changes a stage in one function that asks it
first; a change it does not name stops a test, and on a server puts the
whole move back. There are two ends: arrived, or put back. The agent's record
says the new machine as soon as everything is in place, but the move is over,
and settled there, only when the agent's process is up. One that was not at
work has nothing to start: it has arrived when all of it is in place.

| Stage | Until | Cancel | Too long | This server restarts |
|---|---|---|---|---|
| queued | others at either machine are over | not begun | twelve hours: not moved | looks again |
| waiting | its machine's update is over | not begun | an hour: not moved | waits on |
| looking | both machines were looked at again | not begun | ten minutes: not moved | waits again, then looks |
| finishing | the drain is over | it stays | the drain's own waits and half a minute: it stays | put back |
| stopping | its machine says that its process has ended | cancelling | as long as a move waits for a machine: given up, as if cancelled | goes on |
| cancelling | the same | | a minute with its machine there: it starts again; while that is away it waits | stays cancelled |
| carrying | every part is there | put back | five minutes without a word: put back | goes on |
| paused | the machine is back | put back | ten minutes since anything more came: put back | goes on |
| placing | the new machine says it is in place | put back | five minutes: put back | goes on |
| starting | its process is up there | put back | ten minutes: put back | goes on |

Nothing is packed because nothing was heard for a while: the old machine has
to say that the agent's process ended, or the folder could still be written
to as it is read. The stop is asked for again every quarter of a minute and
as that machine comes back.

At most two moves go on at one machine, sending or receiving
(`Loopyard.Moves.Turns`). The rest wait in the order they were asked for,
before their agent is stopped, so it goes on working until its own folder is
next. That also bounds what moves take of a link: a stream each, of the 64
that terminals, ports and screens share. What waited is looked at again when
its turn comes, the room there included. An archived agent's move waits in
the same way, asks again every minute and gives up after the same twelve
hours. Once all of it is in place it can only be finished: whatever stops
then is done again, and what is on the new machine is never taken away.

The stages live in the agent's own server and not in a process per move,
since nearly each of them is about that agent's process, its queued messages
and its record, which only that server may change. What takes long is outside
it: the carrying is a process of its own that says how far it is, and can be
stopped at any moment.

The folder a move leaves is `Loopyard.Moves.Sources`' (`moves/sources.json`).
It is kept until the agent has started on the new machine and a day from
then, and is then removed. The agent's page and the Move agents page say
so, with "Keep it", "Remove it now" and "Move it back". It is not removed by
itself, and the page says why, when something in it was not carried, another
agent (archived ones too) works in it or in a folder in it, worktrees
elsewhere hang off its repository, git was told to keep it, agents may start
in it, or it changed since. The old machine says which
(`LoopyardRunner.Pack.Source`): its sender wrote down the list of what it
sent (`moves/sent/<part>`), and a folder is removed only right after every
file was read and is on that list. First the machine the agent went on to
has to say that what was carried is there; while it is away the folder
stays. Until its machine is told to remove it, "Keep it" stops that; from
then on (`removing`) it is not offered. The machine then takes one lock,
the same one a move takes to put its parts in place, renames the folder
aside, looks once more at what is in it and who works in it, by device and
inode and not by how a path is written, and takes it or puts it back
(`moves/checking/`; a runner that stops in between puts it back as it
starts). A removed worktree is removed as git
would: its branch and repository stay. One that stays is looked at every
hour, and has a day from when nothing keeps it.

Why one stays is of two kinds. About the folder itself (it changed, others
use it, it was asked to be kept) it lasts until the hourly look. That a
machine is away or needs its update, or that the agent has not started,
can pass: those are looked at again when a page that shows them is opened
(at most every 30 s), when the agent moves, and when a machine attaches,
which is also how one comes back from its update. The line names the
machine the agent is on now, and "Remove it now" is offered, which looks
again first. A folder that is not there any more is said to be gone, and
that line, like the one for a removed folder, goes after an hour. "Forget
it", where nothing else applies, takes away the line and touches no folder.
All of this is there for an archived or deleted agent too; if it had not
started on the new machine by then, its folder is not removed by itself.

Moving back goes to the folder that was left unless another place is typed.
The same is looked at as before it is removed, when the move is planned and
again as it is put in place, so a folder another agent works in by now is
not replaced; one that was to be kept is, and the summary says so. If it is
still what was left, the new folder is put together from it (a file
that is the same is linked, so no bytes and no room are needed), and only what
differs is sent. The folder that was there is put aside until the agent has
started, so a move back that is given up leaves it as it was. A folder sent before
its machine wrote such lists is known again by the hash of all that was
sent, when the server kept one; otherwise it cannot be checked, is not
written over, and the summary says to rename it first. The same is said, with the update that is
missing, when that machine is too old to look.

A runner keeps a small ledger of what a move has there (`moves/<move>.json`
in its folder). What it takes away is first renamed to a name of its own
(`.loopyard-leaving-<random>`, noted in `moves/leaving/`) and then removed,
however long that takes (`LoopyardRunner.Pack.Away`). Writing and taking away
are done by processes of the runner's own: Tether kills a stream's handler
as its connection ends.

A worktree joins its repository when the new machine has it
(`LoopyardRunner.Pack.Git`). The new machine looks where the repository is
on the old one first, then under the folders agents may use, for one that
shares its history (it holds the first commit). The worktree's files come
from the pack as always; with them come the git folder that is the
worktree's alone (HEAD, index, logs), the commits the repository there
lacks as a git bundle, and the objects the index names that no commit holds
(what was staged). There, the bundle and objects are added to the
repository, the worktree's git folder becomes `.git/worktrees/<name>`, and
the folder gets its one-line `.git` file. Git is never run in the arrived
folder, so nothing in it is rewritten: the index is the bytes that were
sent, and staged and unstaged work is as it was. A branch that is checked
out there already, or that has commits the worktree does not have, is said
in the summary and stops the move before anything is sent; it is looked at
again as it is put in place. A move that fails or is put back takes the
registration and the branch away again. Objects that were added stay,
unreferenced, until git clears them.

When the repository is not there, the worktree arrives as a repository of
its own with the whole history (its `.git` put together from the
repository's git folder and the worktree's own), and worktrees of the same
repository that move later join that one: the history travels once. A
worktree in the middle of a merge or rebase, one without a commit, and
either machine without git also travel that way.

A move is several parts (each folder, the files beside them, the attached
files, the session record), and they are one thing. Each part is written
and checked on the new machine and then waits beside where it goes. When
every part is there the mothership sends one list of what it saw arrive
(each part's count, size and hash) and the runner puts them all in place, or
none (`Pack.commit/2`, asked as `place`). It writes down what it is about to
rename before it does, so a runner stopped in the middle takes it out of its
place again as it starts. Asked twice, because the answer was lost with the
link, it says the same again. A part that is missing or has changed on the
disk is sent again; anything else that is wrong fails the move with every
part back where it waited. The agent is marked moved only after that
answer. So a move never ends "moved, but without its session".

Claude Code keeps a session under `~/.claude/projects/<the folder's path,
every character that is not a letter or digit made a dash>/`, so the record
is put where the new path says, and a changed path is written into it. An
agent whose record is not on the old machine at all is said so in the
summary, before Move: it starts fresh from its notes there.

Before Move, one summary: from, to (the path can be changed), what goes and
its size against the room there, and what was looked at, a line each. A
start folder that holds several projects lists them, the ones the agent
worked in chosen (read from its steps). After Move the agent's page shows
eight steps from what the machines say: finishing up, stopped, packing,
sending, unpacking, checking, putting in place, starting. An agent at work
comes to its stopping place the way it does for an update of its machine,
through the same code (`Loopyard.Agents.Pause`, the pause marked as the
move's): its turn is given a while to finish by itself, and one that does is
never interrupted; what it left going is given a while; only then is it
interrupted and asked for a note, each wait bounded, and "Stop now" ends the
waiting. One at rest skips that. A move asked for while the
agent's machine is being updated waits, saying so on the agent's page, and
is worked out again and begun when the update is over. On arrival the agent
is told where it now runs and that tools, runtimes, services and paths may
differ (`Loopyard.Inference.Handoff.arrival_prompt/7`).

Agents that are stopped or never ran move without being started, and
start on the new machine with the next message. Archived agents move too,
from the Move agents page, which lists them marked: one has no server of
its own, so the queue carries it (`Loopyard.Moves.move_archived/3`), its
record says where it now is, and it stays archived. "Bring it back" in the
list of what moved (`Loopyard.Agents.unarchive/1`) makes it an agent again,
and it starts there with the next message, told that it moved.

Several agents go as a queue of single moves kept on disk
(`Loopyard.Moves.Queue`), one after another; agents that share a folder go
together, the folder once; one that fails does not stop the rest.

A machine is offered as somewhere to move to only when its runner says it
packs the way this server does (its `pack` service is `"listed"`). One that
packed before there were lists says `"available"`, and a server from then
looks for that word: whichever of the two is behind, the move is not
offered, the page says "It needs its update first.", and no agent is
stopped. Being behind is not a reason by itself: a runner that says
`"listed"` and is older in other ways takes part, in both directions, since
the pack is the same and is checked the same. What it cannot do comes after
the move: it wrote no list of what it sent, or cannot say that it has what
was carried, so the folder that was left stays until it has its update. A
change to how a pack is laid out needs a new word there.

`test/chaos/run` proves this with a real mothership and two real runners
on one computer, the runners reaching it through a proxy that cuts,
stalls, slows, corrupts and counts. After each case it checks that the
source is byte for byte as it was, that the target is whole or has nothing,
that the agent answers on exactly one machine in its same session, that
nothing is left running or half-written (or, where a move is put back, only
what is kept for the next try), that the steps said what happened, and that
the move then succeeds and leaves nothing. For a link cut half-way it counts
the bytes on each leg. Three more cases carry what is not a move (turns, a
terminal through a cut link, a port and the screen, at once) between this
build and the one before it, whichever end is the older. What it found and what was fixed: progress was not
shown until the end on a slow link (a monotonic time compared with zero);
a full disk was reported as a pack that could not be read; a folder
emptied under the arriving pack still passed the hash check, which is why
the disk is looked at as well.

Limits known: a file is read twice on the old machine, once to list it and
once to send it, and the list is held in memory on both machines while
it is packed (under 60 MB for 100,000 files, which take 16 s to list; 1.2 GB
in three files takes 1 s); the new disk has to keep modes, so a folder does
not move to one formatted ExFAT; messages from the sending machine no longer
wait behind the pack on a slow link (another agent there answered in 0.26 s
at 100 kB/s), except once when a fast link turns slow in the middle of a
connection, until Tether has measured it again (12 s, right after 85 MB/s);
the same path on both machines could not be run on one computer with two
runners. The real Claude Code and Codex were seen to carry
on their session in a moved folder against a stand-in for their services,
not a real account (`move_real_cli_test.exs`).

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

**Not carried over:** compose, volumes and code sync; V1's port registry and
proxies (ports came back in a different shape, see "Ports" below); the terminal and SSH server; the system pages; the ACP and Codex
adapters and the containment machinery; system agents and the fleet watcher.

**Talk to Claude Code directly, no ACP.** The CLI's own stream carries
everything needed, including images, questions, permissions and sub-agents. ACP
flattened tool results to text and hid screenshots.

**Runner dials home over Tether; it does not join the Erlang cluster.**
Clustering is all-or-nothing trust: any node can run any code on any other. The
mothership holds every account's token and the runner machine is where an agent
runs arbitrary commands. Tether lets each side answer only the messages it has a
clause for, with plain data only. Dialling home also works through NAT. The
cost is that remote inspection is limited to what the runner reports.
*Would change if:* every machine is equally trusted and the vitals report proves
too thin.

**Erlang terms on the wire, Elixir on both ends, one codebase.** No JSON schema
to invent or keep in step. The runner is not a second program to ship: it is
the same file as the server, started with `loopyard runner start`.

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
text editor. The home's shape has a number, kept in its `format` file
(`Loopyard.Format`): at start the server runs, in order, the steps an older
home has not had, and refuses a home written by a newer build. A home with no
number is format 1. There are no steps yet; a change to a record's shape adds
one at the end. The runner's own folder has no such number.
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

**The local runner is a separate, detached process** started by the mothership
(`lib/loopyard/local_runner.ex`) and left running. It owns the processes, so it
has to outlive a mothership restart. From the packed file it is that same file
run as `loopyard runner start`; from a checkout it is `mix runner` in `runner/`.

**One command, and flags.** `loopyard` alone starts the server, with the
server's flags straight after it (`loopyard --lan`); `loopyard server start`
is the same thing spelled out. `loopyard server start|stop|password` and
`loopyard runner start` (`lib/loopyard/cli.ex`, `runner/lib/loopyard_runner/cli.ex`).
The program decides what to become when it starts (`application.ex`). Settings
used to be environment variables because that was the least work under
`mix phx.server`; there are none now. `mix loopyard ...` and `mix runner ...`
take the same words from a checkout.

**Packed by a short script of our own, not Burrito.** Burrito was the first
choice. Its repository was archived on 2026-12-01, the day before this was
built; it needs one exact old version of Zig to build; and it deletes older
unpacked copies when a new version first runs, which here would pull the
program out from under a runner that is still working. `rel/launcher.sh` is a
short shell script placed in front of a compressed `mix release`: the first run
unpacks to `~/.local/share/loopyard/<version>-<hash>` and every run after
starts from there. Older copies go once the new one was called good, all but
a few (On disk, above). On a Mac the shell and the release are inside a
native program (Signing and naming, above). `MIX_ENV=prod mix package` builds it into `dist/`.
A build is published by pushing a tag that starts with `v`:
`.github/workflows/release.yml` builds `dist/loopyard-macos-arm64` on a Mac
runner and attaches it to a GitHub release of that name; `curl -fsSL https://loopyard.ai/install.sh | sh` (the script lives in
the website repo, `priv/static/install.sh`) downloads the latest release into
`~/.local/bin`. There is no Homebrew formula and no Linux or Intel build yet.
*Would change if:* a maintained packer appears that also brings its own
runtime for other systems, or Windows matters.

**One server per home.** The server listens on a socket file in its home
(`LoopyardRunner.Single`, the same guard the runner uses). A second
`server start` on that home is refused, and `server stop` asks over that
socket, so nothing depends on process ids.

**One front door.** Loopback by default, a password on every page once one is
set, and one must be set before it listens anywhere else. No user accounts:
there is one owner, and the user name the browser asks for is not looked at.

**An account is a token and nothing else.** A signed-in Claude config directory
would also work as an account on the machine that has it, and would have saved
pasting a token for the eval. It was left out: such a directory is a sign-in
plus its own settings, hooks, plugins and session files, so moving an agent to
it would change how the agent behaves, not only who pays, and its conversations
would sit somewhere else. With tokens every account runs in the same setup and
the same session files, and any machine can use any account.

**Between turns is not idle.** Claude can end its turn with a command still
running and wait for it. The process then takes input, and the work is not
finished. Loopyard keeps the list Claude reports (`background_tasks_changed`),
shows such an agent as "In the background" rather than "Ready", and a
move treats it as work in flight: no note is asked for (the conversation
already holds everything Claude knew), but once the new process is up Claude is
told which commands the move stopped and to start them again if still needed.

**What a turn cost is read from Claude's running total.** Claude Code prints
`total_cost_usd` with every finished turn: one running total per session, at
API prices. Measured on real records: it carries on through a resume, onto
another account too, and starts from nothing with a new session. So a turn's
own cost is the step up from the total before it, counted against the account
the process was started on (`Loopyard.Inference.Reader`). On a subscription
nothing is billed per turn; the figure is the one measure of use that compares
across models, agents and accounts, and the fleet page says so. How much of an
account's limit is left is never worked out from it: that comes only from what
Claude reports about the limit windows.

**The fleet page is a reading, not a store.** `Loopyard.Fleet.snapshot/0` asks
each agent, account and machine as they are now, on every change and every
five seconds. Nothing new is kept on disk; spending is folded from the same
record the conversation is.

**A sub-agent's page is a reading too.** `/agents/<id>/tasks/<call>` is
addressed by the id of the tool call that started the task. The agent's server
picks the task's items out of the conversation it already holds
(`Reader.part_of?/3`: what ran under that call, and later calls that name the
task), and the page follows the same messages the agent's own page does. No
process, store or topic was added for it. The reader keeps one map of tasks
not yet over; "left in the background" and "going on now" are both read from
it, where there used to be two lists.

**Watching is a page with no way to act, not a switch.** A watch link opens
`WatchLive` and the task page under `/watch/<token>`. The task page has no
`handle_event`, and `WatchLive` answers only the reader's own scrolling
(`earlier`, `later`, `latest`), so there is nothing a watcher's browser could
send that would change anything; a test holds that. The pages are built from
the same components as the owner's (`UI.focus`, `Chat.conversation`, the
`Scroll` hook, and `Chat.Window` for the part of the conversation on the
page: the latest 60 items, more as the reader scrolls). The link is made at
the Loopyard Link while browsers are let in there, else at the address a
browser on the network uses (`Loopyard.Connect.share/1`). They take the address
they hang off (`/agents/<id>` or `/watch/<token>`) and whether to show an
open question without its buttons. The token is 32 random bytes, shown once
and stored only as its SHA-256; it is checked when a page opens and again
every time the agent changes, which is how ending a link reaches a page that
is already open. The watch routes are their own live session outside the
password gate, so nothing reachable from them leads to an owner's page
without a new request that meets the gate. The token is a route parameter
named `token`, which the log filter already blanks.

**One file read, and a narrow one.** A background command writes its output
to a file on its machine, and its page shows the end of it. That is the only
time a runner reads a file because it was asked to, so the path never comes
from an address or a person: the reader takes it from Claude Code's own words
about a result it marks as a background task, and keeps it only if it is
`…/tasks/<that task>.output`. The runner checks again for itself
(`LoopyardRunner.Peek`): that shape, an ordinary file and not a link, owned by
the runner's own user, for a process it is running, last 32 kB only. The text
is shown escaped in a `<pre>`; nothing acts on it. It is asked for every two
seconds by the page while it is open and the command runs, and kept nowhere.

**Pages are compositions.** A page about one thing going on (an agent, a task)
is `UI.focus`: the bar, the scrolling middle that keeps to the newest, the
foot. A page of places is `UI.shell`. A run of conversation items is
`Chat.items`. The agent page was hand-built before the task page needed the
same shell; now both are the one component, so a fix to the layout at any
width is made once.

**One frame for every page.** `UI.shell` (a page of places) and `UI.focus`
(a page about one thing going on) draw the same three columns: the rail on
the left (288 px, from 768 px up), the page in the middle filling what is
left, and an optional column on the right (from 1280 px up) for what the page
is about or what is added there. The whole page is one screen tall and each
column scrolls inside itself. Below 1280 px a shell's right column goes under
the page, and an agent's is behind its gear button; below 768 px there is no
rail: its home page (`/`) opens with Fleet, Accounts, Machines and Ports as
four large buttons, each with a line on how it stands, over the agents; every
other page has ‹ Home across the top, and an agent's page has a ‹ back. (It
used to be five words across the top; Brad, 2026-12-05: "sucks on mobile",
make it a home screen of big buttons.)
Lists of agents, accounts and machines are tiles in a grid that takes more
columns as the screen widens. Buttons and inputs are 44 px tall on a phone
and 36 px from 768 px up.

**The rail is a LiveView of its own** (`RailLive`, rendered inside every
page's). It lists the places and every agent with its status, and follows
them itself, so no page has to know about the other agents to show them.

**An agent's right column is for watching; its settings are a step away.**
Beside the conversation it says what the agent is, what it is running, its
usage, and what it runs as (model, effort, account, group, process) in small
type, with one Settings button. Settings open over the conversation at every
width (the gear on a narrow screen, that button on a wide one, the model in
the message box) and close with Done. What follows is the settings.

**The settings are what it is, then one row per setting.** Name,
folder (one line, cut at the front) and status; how full its account is; what it is running now; then
Name, Group, Account, Model, Effort, Tool output and Watch links, each a row
showing what is set and opening in place to change it (one open at a time,
kept by the server). A model and an effort are shown by what holds
("Opus 5.5", "Medium"): the one set, else the one Claude says is in force;
the word "default" is never shown. An account is shown by the Claude login
noted for it, when there is one, else by its name (Claude does not say whose
a long-lived token is). Effort (`Agent.effort`: low, medium, high, xhigh, max,
or nil for Claude's own) goes to a new process as `--effort` and to a
running one at once; the row shows what Claude says is in force. The
message box floats over the conversation: `focus` puts its foot at the
bottom of what scrolls (`sticky`), so the conversation passes under and
around it, and at the end it sits below the last line and hides nothing. It
stands 8px past the text on each side on a phone and 16px from a tablet up.
A phone browser's own bar floats over the foot of the page (Safari's
address bar). Every page is as tall as the screen with that bar away
(`h-page`, `100lvh`, in the flow because Safari draws under its bar only
what is in the flow; `app.js` returns it to the top if a phone has moved
it for the keyboard) and never scrolls itself. Safari colours its
own bars from the body, so a phone page that is all column (`page-shade`,
the agents' page and the phone's home) gives the body the column's colour. What
scrolls shows under the bar; `--bar` (`100lvh - 100dvh`, nothing where there is no such bar) is
how much the bar covers, and `pb-safe` and `pb-bar` keep the message box and
the end of each page clear of it. Checked in the iOS simulator's Safari.
Kept on a home screen or in a dock, Loopyard opens as an app of its own:
`priv/static/manifest.webmanifest` gives the name, the standalone display
and the icons, which are the brand's own (`packages/brand/priv/icons`,
served at `/icons`). Every safe area is cleared through tokens
(`--safe-top`, `--safe-bottom`, `--safe-left`, `--safe-right`). From an
iPhone's home screen iOS reports a large viewport taller than the window and
does not tell CSS it is an app, so `app.js` marks the page from
`navigator.standalone` (`html.app`) and the page is pinned to the window.
Checked in the iOS simulator: added to the Home Screen, opened, message box
clear of the home indicator.
The Attention/Group choice (`segmented`) is two words over a hairline, the
one in force in ink with the line under it dark; no box, and both one
weight so choosing moves nothing. The conversation's
gutter on a phone is 16px, so the message box stands 8px from the screen's
edges.
An agent's state before its name in the bar is `agent_mark`, the mark its
row in the column has, the same size and the same gap. It
says both between the paperclip and Send ("Opus 5.5 · High");
pressing that opens the settings at Model. Tool output is `settings.json` in Loopyard's home
(`Loopyard.Settings`) and applies to every agent.

**A new agent asks for a folder and little else.** Machine and account
choices open in place. Models use the same tiles as the conversation.

**An account is signed in from the page** (`Loopyard.SignIn`). It runs
`claude setup-token` on the mothership's machine under a pseudo-terminal
(`script`), reads the address it prints, and shows it as a link. The owner
signs in with Claude on any device and pastes back the code Claude shows;
that is typed into the command, which prints the token, which goes to
`Accounts` and nowhere else. If the browser ends instead on an address of
its own machine (`localhost:PORT/callback?…`), pasting that address makes
the same request on the mothership's machine, to that port and path only.
Pasting a token still works. Each account has a page (`/accounts/<id>`):
usage, its agents, rename, sign in again, remove.

**Another machine joins with one line.** Add a machine makes a code that works
once, for an hour, in one line to copy (a Copy button beside it):

```
curl -fsSLk --pinnedpubkey 'sha256//…' https://ADDRESS:4040/machines/join/CODE | bash
```

`GET /machines/join/:code` is the script for that code (`InstallController`);
fetching it does not spend the code. It works out the system and chip, fetches
`/download/loopyard-<os>-<arch>` into `~/.local/bin/loopyard`, and runs
`runner install` with the address, the key, the ways it may link and the code, the
machine named as macOS names it (`scutil --get ComputerName`) and agents
allowed to start in its home folder. The runner makes the machine's own key,
posts the code, the name and the key's certificate to `POST
/machines/join/:code`, which spends the code and makes the machine, and
launchd keeps it going from then on. Every fetch is held to the mothership's
key. The machine shows on the page by itself when it joins, named, and is
renamed on its own page; "Show a new command" there joins it again with a new
key. `LOOPYARD_RUNNER_FOREGROUND=1` before `bash` runs the runner in the
terminal instead of installing it. The address is the one the page was opened
at (the relay's too), or, opened on the server's own machine, its first
network address, or its address at the relay. The ways it may link are the
machine link (`--link`, at the host the line was fetched from, or the
server's first network address when that was the relay) and, when remote
access is on, the relay (`--relay`); so a line made through the relay works
from anywhere, and a machine at home links directly, for free.
On Linux the script says joining that way is not built yet and stops. The
mothership hands out its own program for machines of its own kind, and
whatever builds are in `downloads/` in its home for the others. Neither the
script nor the program holds a secret. Each machine has a page
(`/machines/<id>`).
How to check all of this by hand, directly and through the relay, with
what was seen last time: [testing-machine-links.md](testing-machine-links.md).

**Adding is a tile, not a column.** The lists of agents, accounts and
machines each end in a dashed tile that opens the form on a screen of its own
(`/agents/new`, `/accounts/new`, `/machines/new`). The right column is kept
for pages about one thing: an agent, an account, a machine.

**A message typed while Claude works goes to Claude at once** (2026-12-05,
replacing "what waits goes together" for the mid-turn case). Claude Code
takes a message typed mid-turn at its next step; Loopyard used to hold it
until the turn ended, which stacked "Waiting" cards and answered later. Now
it is written to the process straight away and shown in the conversation
where it was sent. It can no longer be taken back. Messages still wait, with
their X and "Send now", only when no process can be reached (none running
yet, or the machine away). The message box is a card: the text, and under it
a paperclip and a round Send that is grey while the box is empty and filled
once it is not (CSS `:placeholder-shown`, no script). Tool calls one after
another are drawn as one block with hairlines between (`data-kind` on each
item and three rules in `app.css`).

**A page left open across an upgrade reloads itself.** It reconnects to the
new server and is sent the new markup while still holding the old
stylesheet, so it draws wrong (Brad, 2026-12-05: the bar's three columns
stacked into a staircase). `LoopyardWeb.Fresh` is on every live session: when
a page connects holding files that are not this build's
(`static_changed?/1`), it is loaded again once, where it was. What was typed
and not sent is lost in that reload.

**On a phone an agent's back arrow opens the agents column.** `/agents` is
the left column as a page (`RailPageLive`): the places, then every agent
with what it is doing. Going from one agent to another is back, then a
press. It used to lead to the home page of buttons, two presses from any
other agent (Brad, 2026-12-05). The mark at the column's top still leads
home.

**The agents column lists whoever needs a person first.** A toggle at the
top of the list, "Attention" or "Group", kept per person
(`Settings`, key `agents_order:<person id>`). Attention is four sections,
each by name: Needs you (asking, stuck, offline), Working, Ready (done,
waiting for the next word), Idle (no process). Group is the groups as
filed, with each group's plus. On a phone the agents are a page of their
own (`/agents`): the column as it is beside an agent (the mark that leads
home, a plus for a new agent, a gear for Settings, the agents, no places).
It is one address for every agent, so it marks none as the one it was
opened from. An agent's back arrow leads there.

**The agent's settings open over the conversation, never in its place.**
The gear (in the bar, or at the top of the right column) opens them as the
same popover every menu is (`UI.Panel.panel_popover`): on a screen with
room it hangs from the gear and the conversation stays where it was; at a
phone's width it is a sheet up from the bottom edge, as every menu is
there; in the app's wide window, whose gear is its own toolbar's, a card in
the middle. Escape, a tap outside, the cross or the gear again shut it.
They used to drop down over the top half of the chat (Brad, 2026-12-05:
"yuck"), then took the middle over, full height, which on a desktop
whisked the conversation away (Brad, 2026-12-14: "Clicking on 'Settings'
sucks so bad on desktop").

**A run of steps is one line, and a turn has an address.** Between what
Claude says, it thinks and uses tools, often many in a row. In the
conversation each such run is one item, a stack (`Chat.Stack`): a mark for
how it stands (running while any step is, in error if one failed), what was
done counted by kind ("Ran 5 commands, edited 2 files"), and under it
whatever is running now. A picture a step made still shows where it
happened, and a sub-agent or background command keeps its way in. A stack
keeps only what its line needs of each step, so the page holds no tool
output for the sake of a count. The line opens the turn the run is in, at
`/agents/:id/turns/:item` (any item in the turn names it): the person's
message and everything up to the next one, each step drawn as itself. It
is the same page at another address (`AgentLive`, `:turn`), so opening and
closing it is a patch and the conversation stays where it was. `UI.focus`
draws it once (`detail`): the right column on a wide screen, in the place
of the agent's own column, and over the whole screen on a small one. With
"always show what tools were given" on, steps are not stacked. Someone
following by a watch link sees steps as before. What opens is a row to
swipe (`#look`, CSS scroll snap, no script beyond bringing the opened one
into view): the turns and the pictures around the opened one, six each
way, in the order they happened, with Earlier and Later at the ends. A
picture in a message opens the same row at `/agents/:id/pictures/:sha`
(`:picture`), so a swipe left or right goes through what happened. A
picture's slide is the picture alone (`data-zoom`), fitted and with its
edge drawn (a dark picture on a dark page has none): two taps, two
fingers, a trackpad's pinch or two clicks make it larger, as its layout
size, so moving over it is the browser's own scrolling. While two fingers
are down nothing else scrolls, the row included. Share is in the bar, a
plain link that says `download` (`data-share`; the app's bar draws it as
its share sign through `data-shell-item`), pointed at the picture in view
as it is clicked: a browser downloads the file, and the app fetches it and
opens the system's share sheet (Save Image, Copy, AirDrop). The app opens
a turn or a picture as a sheet, a page of its own: there the conversation
the sheet would lie over is not drawn at all (`alone`; the app's web views
name themselves in the user agent, `LoopyardWeb.Shell.app?/1`), which about
halves that page, and it is drawn if the page is led on to it. Measured on
the demo's longest agent: 678 elements with the conversation, 187 in the
row itself. A browser still draws both, since a wide window shows them
side by side. Not done: "View in chat"
from a step's own page does not mark a step that is inside a stack.

**Away from the end, an arrow leads back.** The conversation follows new
output only while the reader is within 120px of its end. Scrolled further
up, a round down arrow stands centred over the message box; pressing it
goes to the latest and follows again. The `Scroll` hook marks the
conversation `data-away` and one CSS rule shows the button. Only a hand
leaves the end: a scroll that arrives with the conversation's box a size
the hook has not yet dealt with (a window resized, the app putting one
page in another's place) is followed to the end instead.

**The message box is the whole bottom bar, and it is quiet.** One line under
a rule: a paperclip (files can also be dropped anywhere in the conversation),
the words, and an unfilled arrow that sends. Nothing in it is filled or
boxed, and nothing else is in the bar. While Claude works, the end of the
conversation says so in one grey line with Stop at its far end, which is
where V1 kept it: nowhere near Send. What has been typed and not yet sent
is shown under that line, where it will land, as fainter copies of a sent
message marked Waiting, each with a cross to take it back and one "Send
these now" after the last. There is no tray over the box. (Brad,
2026-12-05: a filled Send beside a red Stop was "brutal", and a tray of
rows over the box "clunky as hell"; V1's calm arrow was the model.) A message sent while Claude is working is
written to it at once and Claude takes it in at its next step, so there is
nothing to take back and no cross on it.

**A running command's address is a link.** Background commands are Claude
Code's own, so the list is free. While one is going, the agent's page asks
for the end of its output every few seconds until it names a local address
(`http://localhost:3000`), then shows it as a link to that port on the host
the page was reached at. It is a plain link: nothing is proxied, so it opens
only if that port can be reached from the browser.

**Sound is the browser's.** A button in the rail turns it on for that
browser. `RailLive` sends a `chime` when an agent finishes, asks, or loses
its machine; the `Sound` hook plays a short tone made in the browser, with
gain that rises and falls so nothing clicks. V1 made sound on the server and
streamed it, which was seconds late.

**One typeface: the system sans.** The first screens of V2 were set in a
serif, following a stale comment in the Tailwind config. V1 used the system
sans and so does V2 now, set once on `<body>`; mono is for commands, paths and
code.

**A tab's title is set as the change arrives.** LiveView puts a changed title
on the next animation frame, and a tab in the background has none, so the
title of a window left open would not move until it was looked at. Eight lines
in `app.js` set it from the same message.

**A new agent fits on one sheet.** `NewAgentLive` at `/agents/new` shows
the machine and folder together, followed by the account and the available
models. A single machine needs no menu. The plus beside a group carries
the group into the sheet. The folder gives the agent its first name.

The folder box starts at a permitted root. Up to three recent projects
on that machine appear below it. Browse or type to see more. On the
local machine a path lists folders inside it, with `..` to go up, and a
name searches for matches (`Folders.search`). Only the latest lookup for
the current machine and path can update the list. Picking a folder updates
the focused input through the `Picker` hook. A remote folder needs its
path on that machine. Changing machines starts at the new machine's root.

The account determines the model list. The selected model is visible,
including a usable default when the sheet first opens. A limit can make a
choice unavailable. Create checks the selection again, opens the new
conversation once, and leaves starting the process to the first message.

**A conversation opens on its tail.** An agent's page draws the latest 60
items and the count of the rest; scrolling to the top, or the button there,
brings the 60 before, keeping the reader's place. A page that drew a whole
long conversation took seconds; the same one now arrives in about 125 ms.

**The page is a window on the conversation, never more than 120 items.**
Scrolling back used to keep every item it passed, so a long read back left
hundreds of heavy items in the page and an iPhone dropped frames and grew hot
(Brad, 2026-12-08: "treat DOM as a very scarce resource... render what's
coming and remove what's gone"). Now a piece brought in at one end takes as
many off the other (`@window` in `AgentLive`; a stack counts as one): back
up, the newest go from the bottom and a "Show later" button stands there;
scrolling down to it brings the next 60 and lets the oldest go. While the
page stops short of the newest item, what the agent adds is not drawn after
the gap, only counted under it; the arrow to the latest, or sending a
message, draws the page again on the end and follows it. At the end, new
output joins the page and the oldest item leaves it once there are 120. The
server knows what is on the page (`page`) and holds the rest (`held`), so a
late change to an item off the page is not put in the wrong place. The
`Scroll` hook keeps the reader's place through all of it: it notes the item
at the top of what is seen and how far down the conversation it stands, and
after any change moves the scroll by as much as that item moved, whatever
was added or taken away above it. It does what a browser's scroll anchoring
would, which Safari does not have, so the browser's own is turned off.

**One thing has a page of its own.** Every message and tool call has an
address, `/agents/:id/items/:item`, opened in a new window from its card,
where a running command keeps filling in and nothing is cut short. Copy
there asks the server for the raw text (`…/raw`, plain text) rather than
reading the page; View in chat goes to it in the conversation, loading back
to it if need be. Over plain http a browser gives no clipboard, so Copy
opens the raw text instead.

**Prose keeps a reading width; code and cards take the column.** Text is
held to about 68 characters; code blocks, tables and tool cards run the full
width, and a code block follows light and dark like the terminal.

**Usage is what Claude last said, and says when.** The panel shows the
account's windows with how long ago Claude reported them, and under it what
this agent spent in the last day at API prices. Claude reports limits only
on a turn, and with a `setup-token` it does not say whose account it is, so
a figure can lag claude.ai and cannot be checked against a name.

**Ports: an agent says what it serves, and Loopyard carries it over the
link.** Each Claude a runner starts is given a small MCP server of Loopyard's
own, so it knows it runs under Loopyard and can say what it has started. The
mothership adds it to the command only when the machine's runner offers it
(an `"mcp"` entry among the facts in its `hello`): `--mcp-config=` with
`{"mcpServers": {"loopyard": {"type": "stdio", "command", "args", "env"}}}`,
the command being the runner's own program as `loopyard runner mcp --home
<runner home> --agent <process>` (from a checkout, `mix runner mcp` in
`runner/`), and `--allowedTools` for its three tools so using them never
asks. Claude is told in its brief to register any dev server it starts.

The tools are `open_port` (a port and a name), `close_port` and
`list_ports`. The MCP mode (`LoopyardRunner.MCP`) is hand-written JSON-RPC
on stdio, a line per message, with no dependency, and keeps nothing: each
call goes to the runner over a socket file in the runner's home,
`ports.sock`, which only the runner's user can open
(`LoopyardRunner.Ports`). The runner asks the kernel which process is at the
other end (`LOCAL_PEERPID` on macOS, `SO_PEERCRED` on Linux) and accepts the
call only if that process is the agent's own Claude or something under it,
so one agent cannot register ports for another. It looks up what listens on
the port with `lsof` (pid and program name, never the arguments) and says
`port_opened` over the link; the mothership gives it a port of its own from
4100 to 4199 (`--ports`), on the address the web server listens on, and
answers `port_ready` with the addresses, which is what the tool returns to
Claude. When the process ends its ports close, at the runner and at the
mothership.

Claude is given `localhost` addresses and writes them into its messages,
where `localhost` means the agent's machine and not the reader's. A link to
`localhost:PORT` in what Claude writes is pointed at the host the page was
reached at (`Markdown.to_html/2`, given `{host, ports}` by the agent's
page): Loopyard's own port for a registered one, whichever of the two
numbers Claude wrote, and the same port otherwise. The link's words change
with it; a command in a code block does not. Read on the machine itself
nothing changes. Only the agent's page does this: a sub-agent's page, a
message's own page and a watch link show the link as written.

A connection to one of those ports is carried over the existing link, with
no second connection, as a Tether stream (`Tether.Stream`, Tether's wire
revision 6): an ordered flow of bytes both ways inside the runner's own
connection, on the same socket, TLS session and identity as its messages,
whichever way it came (the socket file on the server's machine, the machine
link directly, or through the relay, sealed). For each visitor the door let
in, the mothership opens a stream to the runner of the port's machine with
the open `{:port, proc, port}`, and only for a port of one of that
machine's own agents, on that machine's own link. The runner's handler
(`LoopyardRunner.Link.Handler.handle_stream/2`) accepts it only for a port
that process registered, below 32 connections to it, and only once it has
dialled that port on its own loopback (127.0.0.1, then ::1), never anywhere
else: the open has no address in it. Otherwise it refuses (`:not_open`,
`:busy`, `:closed`) and the door says "Nothing answered on this port" or
"This port is busy". The mothership's handler takes no stream at all: a
runner cannot open one to the server. Bytes then go both ways
(`LoopyardRunner.Forward`, the same module at both ends), each direction
ending by itself: a half-closed connection stays half closed.

**A transfer that breaks looks broken.** When a stream ends without its
other end closing it (the machine's link gone, the stream reset), `Forward`
cuts its socket rather than closing it, and the door passes that on: the
visitor's connection is reset too (linger 0), from beneath the TLS for a TLS
visitor, with no close_notify. So curl says 56 ("Connection reset by peer")
for an answer with a Content-Length and for one that runs to the close
alike, plain or TLS, where before a close-delimited download cut short ended
with 0, as if whole. Only a reset does this for every client: curl over
LibreSSL (macOS's own) takes a TLS end without close_notify as a whole
answer. A reset is one packet, sent once, and a reader whose window is shut
drops it and would wait for ever (seen on loopback, three times in eight),
so the cut waits while the peer keeps taking what was already sent and
resets only once it has (`Forward.cut/1`); a peer that takes nothing for 5 s
is closed plainly instead (60 s at the runner, where a process of its own
holds the socket for this: a stream's handler has 5 s after a reset and is
then killed): ended, not hung. A clean end (the dev server done, a WebSocket
closed, a half-close) is a clean end as before. Through the relay the
visitor still sees a plain close after the door's TLS stops short: curl over
OpenSSL says 56, over LibreSSL 0, until the relay passes a reset on.

Tether holds each stream to a window that the reader opens as it reads
(1 MB at either end to begin with, wider on a long link that is read fast, and 16 MB for a move:
`Loopyard.Wire.Shapes.stream_window_bytes/0` and `move_window_bytes/0`), so a slow visitor slows the dev server and nothing piles up in
between; streams take turns with each other a 64 KB frame at a time, and
messages go first, so a download never holds up an agent's messages or
another port. A link carries at most 64 streams at once (`max_streams:`,
`Loopyard.Wire.Shapes.max_streams/0`, Tether's default being 32): every
connection to every port of that machine together, where a browser opens
about six to a dev server at a time and the door closes each after one
answer. Past it the visitor gets "This port is busy" (503). At most 1 GB
is held for streams on a link at either end, and only while the readers of
all 64 are slower than their writers: the two moves that may go on at a
machine hold 32 MB at most. A window bounds a download, and a move, on a
long link: about one goes per round trip. At 160 ms, about what the relay's
way takes, 1 MB gives 5 MB/s, 4 MB 14 and 16 MB 37 (Tether's
`bench/long_link.exs`); at 20 ms 39, 135 and 211. That is why it is 16 MB,
and why there are 64 streams where there were 128. A window of its own for
a stream that carries a move would cost less; Tether has one for all of a
link's. A process may have 16 ports and a port 32 connections at once, half of what a link carries, so that one port cannot keep a move or a terminal from it.
The connections went as messages (`tcp_open`, `tcp_data`, `tcp_ack`,
`tcp_close`, `LoopyardRunner.Tunnel`) until 2026-12-20: eight 64 KB pieces
in flight, at most 512 KB a round trip.

A runner from before streams (its Tether speaks only revision 5) is still
let in, its agents run, and it is offered the server's build (`run_build`):
the program, since a kernel carries Tether (Kernel, "Ports, on the
kernel"); until it has taken it, opening a stream there is `{:error,
:unsupported}` with nothing sent, and the door says "<machine> needs its
update" (502) at once and sends people to its page under Machines. The
server's own runner, left over from an earlier server, is replaced as it
attaches, as one of another vocabulary is.

A port given by Loopyard is as open as Loopyard itself, with no password
of its own; the Ports page says so.

Which number each agent's port was given is kept in `ports.json` in the
home, by machine, agent and port. After a mothership restart the runner says
its ports again (`ports`, after `hello`) and each is given the number it
had, so an address an agent handed out still opens the same thing. They used
to be numbered afresh in the order the runner said them, and an upgrade
swapped two of Brad's (2026-12-05). A number kept for one port is not given
to another while any other is free. A kept number outside the range this
run was started with (`--ports` changed) is dropped and a new one given,
and Remove port forgets the number kept for it (2026-12-21). Read through
the relay, a port whose number the relay does not carry
(`Loopyard.Remote.ports/0`) says it opens only on this server's network,
never "In the Loopyard app". `/ports` lists them beside Machines: Loopyard's port, the name, the
machine, the agent, what listens on the far side, and whether the machine is
attached. Each opens its own page, `/ports/<number>`: whether anything
answers there (`Ports.health/1` connects through Loopyard's own port, as a
visitor would, so it needs nothing new from the runner: Answering, Not
answering, or Machine away), checked on opening, every five seconds and on
"Check again"; a button that opens it; and what it is and whose. The program
and pid are as read when the agent registered the port, not live: asking the
runner whether that pid still runs is not built. A port stays listed, at
the same address, for as long as the agent's process runs, whether or not
anything answers: a dev server started again on the same port keeps its
address. "Remove port" takes one off the list (`Ports.remove/1`) without
telling the agent; it stays off while the runner only repeats its list and
comes back when the agent registers it again. What was removed is not kept
on disk, so a Loopyard restart lists again whatever the runner still holds. An agent's own page lists its ports in the side column.

**What waits goes together.** Messages typed while Claude works sit in a
list at the end of the conversation, each with an X to take it back and one Send now
for the lot. When the turn ends (or Send now is pressed) everything waiting
is handed to Claude as one message, so it is one turn however many times
send was pressed; in the conversation they stay separate messages, placed
where they were sent, not where they were typed. (Before, each was its own
turn, and five ideas took five turns.)

**A chat has a window of its own.** `/agents/:id/chat` is the same
conversation with no left column and no side panel, opened from the
"Chat only" row of the agent's settings (not shown on a phone, which has one
window), so several can be spread over screens. Its settings are behind the
gear panel and its title is "name · state".

**Beside the side panel the middle is the conversation alone.** On a wide
screen the agent's bar (name, state, what is running) said again what the
right column says, so it is not drawn there. Narrower, where there is no
right column, the bar is the name, the state and a gear, nothing more.
What is running inside the agent (sub-agents, background commands) is not
listed under the bar (Brad, 2026-12-06: it sat over the conversation and
said what the conversation already says): it is in the right column, under
Running now, which a phone reaches by the gear, and in the conversation
where each was started. The
link to a message or a command at its own address is a chain icon
(`UI.permalink`) that goes there in the same window, as a link does; it is
not drawn on a phone either.

**A board has as many columns as fit.** The tile grid is
`repeat(auto-fill, minmax(18rem, 1fr))` (the `tiles` token), not a column
count per breakpoint: one column on a phone and on a tablet beside the left
column, three on a laptop, seven on a 2560 screen, and a tile is never
narrower than it can be read at. A tile's lines of facts wrap instead of
being cut; only a path is cut short. On a very wide screen the row of
figures at the top of Fleet takes the same columns, so its edges line up
with the tiles under it.

**One name is one person, on any number of devices.** People here are
counted by name, ignoring case and spacing, so the same name from a desk and
a phone is one person looking at two things. The name page offers the names
already here as buttons, and a name typed as someone present is called takes
their spelling. (A name is still not an account: anyone may pick any name.)

**A phone's type is one notch up from a desk's.** 14/16/18/20/24 against
13/15/17/20/24. Body stays at 16px because iOS zooms the page to any field
smaller than that. It was 17/17/20/22/26, which read as too big.

**The page speaks in few voices.** Mono (`.literal`) is only for machine
text: paths, commands, code, addresses, ids. Numbers, money, model names
and states are sans, with tabular figures set once on `<body>`. Two weights,
regular and semibold. One label voice (`.placard`) for section labels, rail
headings, reading labels and states. Every board card is the one `tile`.
`design_system_test.exs` fails the build on a third weight, a raw size, a
size that changes with the screen, or `font-mono` in a page.

**A machine that has only just gone is reconnecting.** For twenty seconds
after a machine drops, or after Loopyard starts, its agents say
"Reconnecting", quietly; only then "Machine offline", in red and with the
trouble chime. A restart of the server is not an alarm.

**Any file may be attached; Claude gets what it can read.** Up to ten
files of 80 MB each (under the runner link's 96 MB frame), by +, a drop or
a paste. Claude takes three kinds of thing in a message, so that is what
goes in it (`Loopyard.Attachments`): a picture as a picture, a PDF as it is
(20 MB at most), and any other file as text when text is what it holds
(code, CSV, a log, Markdown, JSON; 1 MB at most). Anything else (a video,
an archive, a Word or Excel file, a larger PDF or log) is not in the
message at all: it is only saved on the agent's machine (below), the
message says where, and the chat shows it as a file. Claude opens it with
its own tools (frames of a video with `ffmpeg`, say). It used to be turned
away, so a screen recording could not be sent at all. A PDF is
kept beside the agent's record like an image and opens from the message;
text is inside the message and only named there (`UI.file_chip`). That
Claude Code takes a PDF and text this way was read from its code, not seen
in a real turn. A picture is made to fit: one Claude cannot read as it is
(HEIC, TIFF) or over about 3.5 MB is made a JPEG of at most 2,000 pixels a
side when the message is sent, by ImageMagick if the server has it, else by
macOS's `sips` (`Loopyard.Images`). A server with neither can only send
what is already small enough.

**What is attached is also kept as a file on the agent's machine.** Claude
reads a file in a message once, in that turn; asked later to put that photo
on a site, it had nothing to open. So the runner keeps each attached file
under its own name in a folder for that agent, `<runner state>/files/<agent
id>/` (`LoopyardRunner.Files`; on the server's own machine that is
`~/.loopyard2/runner/files/<agent id>/`). The message ends with a note for
Claude saying where each file is, which the conversation does not show;
Claude is started with that folder as one it may read (`--add-dir`) and is
told of it in its brief. A file goes to the machine just ahead of its
message, each time the message goes, so a link that drops between the two
sends both again. Two files of one name are both kept, the second with the
start of its hash in its name; a photo that was made a JPEG to send is kept
as the JPEG. The mothership lists what was kept in
`agents/<id>/uploads.json` (`Loopyard.Uploads`). An agent's Settings has
Files, `/agents/:id/files`: the folder, how much is kept, each file with
Remove, and Remove all. Removing takes the file off the machine; a picture
stays in the conversation. A runner says it keeps files by its "files"
fact; for one that does not, nothing changes. **Not seen with real Claude:**
that it opens such a file later without asking was not run; the fake Claude
of the demo got the note and the files were on disk. Pictures a step made
(screenshots Claude read) are not on this page and cannot be removed yet.

**Codex agents, over ACP (2026-12-16).** An account is Claude's or Codex's
(`Account.kind`). A Codex agent runs `codex-acp` (the npm package
`@agentclientprotocol/codex-acp`, with Codex inside it) behind the runner's
ACP bridge, `loopyard runner acp`: a program between the runner and the
agent that turns Loopyard's stream-json into ACP and back
(`LoopyardRunner.Acp.Translate`, a pure state machine, tested against a
recorded Codex turn in `runner/test/fixtures/acp`). So the rest of Loopyard
reads Codex with the reader it reads Claude with: text, commands with
their output, permission cards, interrupt, models, effort, context and the
week's limit (Codex's `quota/status_update`, as a `rate_limit_event`).
Zed's `codex-acp` was archived and its last release (0.16, a bundled Codex
0.137) is refused by OpenAI for ChatGPT sign-ins; the maintained package is
the one used. Each Codex account has a Codex home of its own on each
machine (`RUNNER_HOME/codex/<account>`), given its `auth.json` from the
process's environment; a ChatGPT sign-in renews itself there, and the copy
is kept when it is fresher than the one the mothership holds. Not sent
back to the mothership yet: one account on two machines at once can end up
with one of them signed out. Signing in is Codex's own device sign-in run
on the server's machine in a throwaway home (`Loopyard.CodexSignIn`,
`/accounts/new/codex`), or an API key. Moving an agent between kinds starts
a new session from Loopyard's record. Adding an account starts with whose
it is (`/accounts/new`: Claude by Anthropic, or Codex by OpenAI), in setup
too; a Codex account signs in again at `/accounts/:id/codex`. Inference
shows token counts and API-equivalent estimates alongside plan limits.
Claude reports a running API cost. Loopyard attributes the change to the
turn's account. For Codex, `Loopyard.Codex.Pricing` applies standard
short-context rates to uncached input, cache reads and output (including
reasoning). ACP totals span requests, so neither a long-context surcharge
nor a particular service tier can be inferred from a large turn. These
estimates use the rate table in the installed build when history replays.
They are separate from subscription charges. Unknown models and ambiguous
cache writes contribute tokens only. A partial dollar total covers only
priced turns. The provider registry selects the optional estimator.

**Installing agents, and rolling back (2026-12-16).** `loopyard install
claude|codex[@VERSION]` installs either on any machine, into
`~/.local/share/loopyard-tools` with versions side by side
(`LoopyardRunner.Tools`); a machine's page has an Install button that runs
the same command through its runner as an ordinary process (an `install-`
proc, `Loopyard.Installs`), so the wire did not change. An agent whose CLI
is missing installs it first and starts when it is there. Every version
an agent came up on is remembered (`Loopyard.AgentVersions`). Claude at a
named version runs from its updater's own `~/.local/share/claude/versions`
or, when that has let it go, a copy fetched from Anthropic's release
server and checked against its checksum.

**One version for every machine (2026-12-22, #146, #150).** The mothership
names the version of each harness piece every machine runs
(`AgentVersions.fleet/1`): Claude Code, codex-acp, and the Node Loopyard
fetches for Codex where a machine has none of its own.

- *Looking.* `Loopyard.Harnesses` asks each maker for its newest release
  once a day and on Check for updates (Machines page): Anthropic's
  `latest`, the npm registry's `latest` tag, nodejs.org's newest LTS
  (`release/0` of each installer, so the server needs no npm or Node).
  Only those few bytes; never a build. A look that fails keeps the release
  known before and says why on the page.
- *Naming.* An owner's pin; else the newest release unless it is held;
  else, while something is held, the newest version that worked and is not
  held. Nil before the server has found any release: each machine runs its
  own newest, as before.
- *Telling.* Each attached machine is told when the named version changes,
  and a machine as it attaches. A runner whose tools report says "follows"
  gets `{:harness, versions}`, keeps it (`Tools.follow/1`, a file in the
  tools folder, so `runner acp` started by an agent reads it too), fetches
  exactly those with the same installers and checksums (`Tools.catch_up/1`;
  Node is now checked against nodejs.org's `SHASUMS256.txt` too) and stops
  looking for releases by itself; it retries a failed fetch hourly and says
  it in its report ("failed"). A runner no mothership has told for three
  days keeps up by itself again, as before. A runner from before is asked
  to start `install-agent NAME@VERSION` for each piece it has but lacks;
  it still rolls forward by itself, but its agents start on the named
  version all the same (by path for Claude Code, `--agent-version` for
  Codex).
- *Starting.* An agent starts on the named version. A machine that could
  not fetch it runs its own newest meanwhile, and the page says it lags.
- *Moving.* An agent whose CLI says it runs an older version than the
  named one is started again on it between turns, resuming its session,
  once per named version (`Agents.Server` `move_to_fleet/1`, on turn close
  and each minute). Only forwards; never on a version the agent has not
  said (read from its log after a server restart); never mid-turn or while
  a question, approval, task or background command waits; and only once
  the machine has the version, so the start names it by path (Claude Code)
  or `--agent-version` (Codex) rather than whatever the machine has on its
  PATH. Once started it says what it came up on.
- *The server's own machine.* The kernel offers bundles to every machine
  but the server's, so `LocalRunner` follows the server's build itself. A
  runner that says "restarts" is told `{:restart, build, :idle}` (again each
  minute): its keepers hold every agent, so it stops once nothing it runs is
  unkept and no tool request waits for an answer, and the server starts the
  new one, which adopts them. Until then it says what it waits on
  ("waiting", agents, asking) and the machine page offers Update now
  (`{:restart, build, :now}`). An ask whose tools' connection closes, or
  whose caller dies, is dropped, so a stale request cannot hold it forever.
  A runner from before is replaced when it runs nothing; until then the
  page says how many agents it waits on, and Update now stops them.
- *Holding back.* A version that does not start on any machine (the
  signal below) is held for every machine: they stay on, or go back to,
  the newest that worked, until a newer release comes. If that one does not
  start either, the version was not the problem and the hold is taken
  back. Holds from before (an automatic pin) are read as holds.
- *The page.* Machines lists each piece: the version, any hold or pin, how
  many machines run it and which lag or could not fetch it, and when the
  server last looked. A machine's page says how that machine stands.

**When a harness fails on a machine (2026-12-21, #143).** The rule: a
machine gets its coding agent's CLI running, upgrades it, and when an
upgrade does not work goes back to the one that did, by itself, saying so
in one calm line ("Claude Code 2.1.400 did not start. That's okay: went
back to 2.1.300, the last version that worked."). How it decides:

- A version is *proven* when its process answered and then finished a turn
  or stayed up 30 s (`prove/2` in the agent server); only then is it
  remembered as one that works. A process that ends before that is one the
  version did not get going, unless the end says otherwise
  (`AgentVersions.cause/2`): exit 77 or sign-in words (the account), exit
  69 (`Tools.unavailable/0`: the version could not be had on the machine).
  Neither of those changes a version; each says one line and waits for the
  next message.
- A first request unanswered for 180 s (`:hello_ms`), by a process that
  has said nothing at all on its stream, on a version the machine has, while
  its machine stays linked, is a hang: the process is stopped and counts as
  not starting. One that has said something is slow, not broken: "still
  starting" is said calmly and it is waited for as long again, then said
  plainly, with nothing rolled back. (Only its stream is seen: a process
  writing to stderr alone counts as silent.)
- An end by SIGHUP, SIGINT, SIGKILL or SIGTERM (what the runner, a
  restart, a build switch or the machine going down sends), or while the
  machine's link was down, is never the version's fault. A build macOS
  kills as it launches ends the same way, so it is said, not gone back from.
- Going back happens once. If the version gone back to does not start
  either, the hold is taken back ("so the version was not the problem")
  and nothing restarts until the next message: never a loop. Two agents
  ending on the same new version both go to the one version gone back to;
  only that one failing takes the hold back.
- The version a process ran is said first in its stderr ("Running
  codex-acp 2.17.0."; `Proc` for a kept Claude build, `Acp` for Codex),
  since the machine's facts are from its last hello and roll-forward may
  have moved on since.
- The handled end leaves no red line; the "went back" line is info, its
  detail the stderr tail. A message the failed version had taken goes to
  the one gone back to, as after a restart.

The table, Claude Code and Codex (codex-acp over ACP, with a fetched Node)
alike unless it says. "Today" is before this change, found by reading (R),
a test with stand-ins (T) or a real run (X).

| Way it fails | Today | Now | How |
|---|---|---|---|
| Not installed | Claude: installed first by the page's installer, the start waits (R). Codex: npm-installed inside the start (R) | The runner installs it as the agent starts (`installing` over the link, input held; `0e80f0a3`); a failed install is said calmly in the conversation, in the installer's words (T). A missing *pinned* version is still fetched by the mothership's install and waited for | `LoopyardRunner.Proc`, `start_failed` `wait`, `Agents.install_failed/3` |
| Download cut short, checksum wrong | Claude: not kept, "could not be fetched, or did not match" (R). Codex: npm's own (R). A pinned fetch failing left the agent on "the agent starts by itself" forever (R) | Not kept, nothing written over, said plainly; the agent hears the install failed (T; X with a stand-in `curl` serving a short build) | `Tools.part/1`, `settle/3`, `install_failed` |
| No network to the release server / npm / nodejs.org | Claude: "not a release Anthropic has" (R). Codex: exit 1 before answering → went back and then "did not start either": a false roll back (R) | "could not be reached"; Codex exits 69 → "is not on this machine and could not be fetched. Nothing was changed" (T) | `Tools.fetch/1`, `Acp` exit 69, `cause/2` |
| Disk full | A raise in the install (`File.*!`), the start ending like a bad version (R) | Room checked first (`Tools.room/1`); any file error said, not raised; exit 69 (T for room and an unwritable folder; a full disk itself not staged) | `Tools.safely/3` |
| No Node / old Node | No npm → Node fetched (R). An old Node used as it is, `codex-acp` (an ES module) failing with it → false roll back (R) | Machine Node used only at 20+, else Loopyard's own, first on the agent's PATH (T) | `Codex.machine_node/0`, `run_env/0` |
| Wrong architecture | Builds for the BEAM's processor: x64 under Rosetta on Apple silicon (R) | The system profile says the Mac's own processor (`sysctl hw.optional.arm64`) (T) | `Systems.*.platform/0` |
| Installed but does not start | Went back, but with a red "stopped unexpectedly" first (T, existing test) | Went back, one calm line, and works there (T; X: Claude stand-in builds, and a stand-in codex-acp 2.17.0 beside the real 2.16.1) | `did_not_work/4` |
| Starts and exits within seconds | Not gone back from: it had printed a line, so it counted as up, and was even remembered as one that works (R) | Not proven → went back ("stopped seconds after it started"), and the message it had taken goes to the version gone back to (T, X) | `proven` |
| Starts, cannot sign in | Claude: up, the turn ends with the 401, no roll back (X, real Claude 2.1.346 with a stand-in token). Codex: `session/new` refused (-32000 "Authentication required"), exit 1 before answering → false roll back (X, real codex-acp 2.16.1, no sign-in) | No version changed; "That is the account, not the version" when it ends; a 401 turn is a proven version (T; X: real Claude 2.1.346 and real codex-acp 2.16.1 with stand-in credentials) | `Translate` exit 77, `cause/2` |
| The updater replacing or removing a version mid-run | Running process unharmed (unlink). The next start of a pin from the updater's folder: "is not installed" in red, stuck (R) | Builds the updater keeps are hard-linked into Loopyard's folder (no copy), newest 3 kept alone; a pin gone anyway is fetched once (T) | `Claude.keep/0`, `refetch/2` |
| ACP handshake fails | `initialize` error: went back (R). `session/new` error: went back (R) | Same, except sign-in errors (above) | |
| ACP handshake (or Claude) hangs | "has not confirmed a request" after 90 s, stuck starting forever (R) | Silent for 180 s: stopped, went back ("did not answer as it started") (T). Said something but never answered: "still starting", then a plain line, no roll back (T) | `{:protocol_timeout}`, `{:hello_late}` |
| Slow machine (load in the hundreds) | Answering after 90 s was fine, with a red "has not confirmed" line (R) | Answering within 180 s is simply a start; after that, see the row above (T) | `hello_ms/0` |
| Stopped from outside in its first seconds (runner stop, restart, build switch, machine down, link drop) | Not counted (no early rule then) (R) | Never counted against the version (T for a runner stop) | `@outside_signals`, `link_dropped` |
| Last good version gone from disk | Claude: fetched (R). Codex: fetched by npm in the start; failing that, a false "did not start either" (R) | Fetched; failing that, said and the pin kept (T) | |
| Two agents starting during an install | Codex: both npm into the same `VERSION.part`, one deleting the other's (R). Two failing on a new version: the second lifted the first's pin as "did not help" (R) | Each install in its own folder, the first to finish stays (T); both go to the one pin (T) | `part/1`, `roll_back/2` |
| Machine offline from the mothership | Agents wait for it; pins live on the mothership, versions on the machine; roll-forward goes on there (R) | Same (R) | |
| `claude --version` not a version (a banner first, a name only, none on the PATH) | First line taken; a page install wrote the fact as the name "Claude Code", shown where the version goes, no Pin (owner's Mac mini, 2026-12-21) | The line with a version; never a name as a version ("Installed, version not read"); none on the PATH: the newest the machine keeps (T) | `OS.version_line/1`, `Claude.current_version/1` |

**What agents need from a new machine.** Each system's profile lists needs
(`LoopyardRunner.Needs`): on a Mac, Apple's command line tools (asked of
`xcode-select -p`, which opens nothing) and git (`/usr/bin/git` counts
only with the tools: without them it is a stand-in that opens an install
window on a Mac nobody may be at). The machine says them as its "needs"
fact; its page says the missing one in a plain line under Software.
Loopyard installs no system software. `xcodebuild -version` is no longer
run on a Mac without the tools, for the same window.

Still open: a machine's facts (what `claude` on its PATH is, which versions
it keeps) are from its last hello, so Claude Code's own updater moving the
PATH's `claude` on is seen at the runner's next link; a pin lifts on a newer
version only then. The version actually run is named in stderr, so going
back is not misled by it. An install by number (`claude@2.1.300`) that
fails is said in the conversation, not on the machine's row. Pins are the
owner's, for every machine: a version that fails on one goes back on all.

### Composing inference sessions

Register a harness in `Loopyard.Inference.Providers` with its account kind,
launcher, initial model choices, rewind policy and optional features.
Implement `Loopyard.Inference.Launcher` to build a runner specification and
identify the installed version. A new credential format also needs sign-in
and provisioning. An adapter with a different wire format translates it
at the runner boundary. Claude takes the common stream directly. Codex
uses `LoopyardRunner.Acp.Translate`. Both use `Inference.Context` for
workspace instructions and `Inference.Protocol` for messages and controls.

`Inference.Session` selects controls from the registration, live options,
current model and handoff state. The chat, model sheet and task page take
the same snapshot. A browser submits the generation it rendered. The server
checks it against the current process, account, model and available controls.
Proposals have individual generations. The record scopes CLI request IDs to
the process and the runner receives the original ID. Reconnecting to a
surviving process restores pending requests and negotiated options.

Codex plans update the checklist. A running ACP child session starts a task
with a private text and tool stream. Reusing the child session for another
turn creates a new task. The task page links to the child's question or
approval in the main chat. Stop appears only while the adapter advertises
cancellation for that child. ACP form questions accept text and string
choices. Secret and unsupported forms are cancelled. Codex follow-ups
steer the current turn when the running bridge advertises support. Older
bridges and turns that decline input use the durable queue. Claude can accept steering
mid-turn and report background commands. Historical tasks remain readable
after a switch. See `plans/inference-composition.md` for verification scope.

## The native app

Loopyard runs as an iPhone, iPad and Mac app made with
[Hyperkit](https://github.com/hyperkitapp/hyperkit) (0.6.0). The pages stay these pages, in a
web view; the frame around them (a bar over each screen with its back button
and buttons, the agents to its left, sheets) is drawn natively from what each
page declares. The app's code is in the private repository `loopyard/apps`,
never here. The app knows one URL of its own: the server's address, which
the person types on its first screen (Loopyard is self-hosted, so there is
none to build in) and can change later in Settings or, on a Mac, Loopyard >
Server Address…. It has no routes and builds no paths. Its user agent ends
`LoopyardShell/<build>`; the server does not look at it and sends the same
pages to a browser. Behind the optional password the app asks once,
natively, and keeps what was typed in the system's credential store.

What the server declares, every one of it inert in a browser:

- **The agents are the screen to the left.** Every page that is not a sheet
  carries one hidden tab (`UI.drawer_tab`): `<nav data-shell-tabs hidden>`
  with a single link to `/agents` that says `data-shell-root`. One tab
  draws no bar. On a phone the app keeps `/agents` as the screen to the
  left of whatever is open: a finger put on the left edge and slid right
  pulls it in, and so does the button at the left of the bar. Choosing an
  agent there puts it in the screen's place (`data-shell="inline"` beside
  an agent, and the tiles on Home), so the agents stay one swipe away and
  the message box has the whole bottom of the screen. There is no bar at
  the foot and no switcher in the title (Brad, 2026-12-06: the glass bar
  of dev.57 lasted a day). The app loads that screen as soon as a page
  names it and keeps it connected, so it is drawn and current when it
  slides in; the last few agents shown stay loaded and connected too, so
  going back to one is a swap, not a load (they are let go when the system
  is short of memory). An agent not yet loaded loads off screen while the
  agents stay where they are, and takes the screen once its page has drawn
  and connected, or after 0.9s: no blank page, no jump to the end.
- **Settings holds the places.** The gear at the top of the agents leads to
  `/settings` (`SettingsLive`): Fleet, Accounts, Machines and Ports, each a
  row with a line of how it stands ("2 working", "3 accounts", "None
  open"), each pushed (`data-shell="push"`) so back returns. A wide window
  keeps the places in its left column and has no need of the page.
- **A new agent is a plus.** `UI.shell`'s and `UI.focus`'s `add` puts a plus
  in the bar (`data-shell-item="add"`, `data-shell-icon="plus"`,
  `data-shell="sheet"`): on Home and at the top of the agents. An agent's
  own bar has none (Brad, 2026-12-06: the agents are one swipe away);
  beside an agent on a wide screen the left column's top carries the plus.
  It says `data-shell-toolbar`, so a Mac's window draws it
  in its toolbar too, and the page's own New agent button, marked
  `in-toolbar`, is hidden there (`.shell-toolbar .in-toolbar`). In a phone's
  browser the button is hidden below `md` and the plus in the bar stands.
- **The bar.** The phone bar of `UI.shell` is `data-shell-chrome="header"`
  with the page's title as its `data-shell-title` value, and the page's
  `<h1>` is `data-shell-heading`: while it is on screen the app leaves the
  bar's title blank, so the name is not said twice. The bar row
  of `UI.focus` is `header` too, its title and facts marked inside it
  (`data-shell-title`, `data-shell-subtitle`). On an agent the ‹ is
  `data-shell-item="back"` (to `/agents`) and the gear
  `data-shell-item="action"` (Done while the settings are open); the
  agent's mark is `data-shell-mark`. On an iPad's wide window the app draws no
  bar of its own: the page is its own chrome and runs to the top of the
  screen, left column included (`.wide-pt-safe` keeps the main column clear
  of the status bar).
- **A turn is a sheet.** The link under a reply to everything Claude did in
  that turn says `data-shell="sheet"`, and so does a picture in a message;
  the page they open says so too, is titled What happened, and its close is
  `dismiss`. In a browser it is the column
  beside the conversation, as before.
- **The sidebar.** The rail's `<aside>` is `data-shell-sidebar`: on a wide
  window a link to a row in it switches the page beside it in place instead
  of opening a new screen.
- **How links open.** New agent and Add an account are `data-shell="sheet"`,
  and both forms say `data-shell-present="sheet"` (`UI.shell`'s `present`);
  the page a flow lands on does not, which is how the app knows the flow is
  over. The new agent's Cancel is `dismiss`. A step (a sub-agent, a
  background command) is a sheet over its agent: the links to it say
  `sheet`, its page says it (`UI.focus`'s `present`), its ‹ is `dismiss`, so
  the app's ✕ closes it without reloading the agent, and a step inside it
  opens in the same sheet. Links leaving Loopyard (Claude's sign-in, a port,
  an address a command printed, a URL in a tool call) are `external`.
- **The window's colour.** `<meta name="theme-color">` is the brand's paper
  (`#fafaf9`) and ink (`#0a0a0a`), light and dark: the app paints its window
  with it before a page has painted.
- **CSS.** `:root` has `accent-color` set to the brand iris (`#7c3aed`, and
  `#a78bfa` dark): checkboxes and radios take it, and the app tints its own
  controls by it. In a phone-width window the app puts `shell-native` on
  `<html>`; under it `[data-shell-chrome]` is hidden and `pt-bar` keeps only
  the rows under the bar. A wide window (a Mac, an iPad at full width) keeps
  the page's own rail and bars.
- **Dictation.** The message box has a microphone beside Send where
  something can turn speech into text (`assets/js/dictation.js`). An
  *engine* does the hearing and says what it heard with the same few events
  (state, transcript with its `final` and `volatile` parts, level, error,
  end), so the box never knows which one it is. Today the one engine is the
  app's: Hyperkit's `window.shellDictation` (its protocol, "Dictation"),
  which hears on the device with Apple's `SpeechAnalyzer` and
  `SpeechTranscriber` (the keyboard's `DictationTranscriber` where the device
  has no `SpeechTranscriber`). No audio reaches the server; only the words,
  when they are sent. The words go in where the cursor was, the settled ones
  kept and the guess after them replaced as it improves. While it listens
  the words are drawn over the box (which holds the same text, unseen): a
  new piece fades in from the accent and the unsettled guess is lighter,
  and the box keeps its end in view, its edges fading where there is more.
  The button stays a quiet circle (never the accent, which is Send's) with
  a violet-into-voice swirl inside it and the glyph glowing with the voice;
  the box's edge turns the same gradient and pulses with it; a chime rises
  as it starts listening and falls as it stops. Send sends what is in the
  box and keeps listening, into the next message. Tapping the microphone
  stops, keeping the text; typing and Escape stop it too. Dictation is the
  person's, not one agent's: going to another agent (from the left column,
  or by dropping a file on one) does not stop it. The words said so far
  stay in the first agent's draft and the next words go to the box in
  front; the left column shows a microphone on the agent being spoken to,
  and a press on it stops listening, and a dot in the voice colour on every
  agent with words in its box not yet sent (a draft, kept on the device),
  gone once it is sent or the box is empty (Hyperkit 0.19.0 makes the app's one
  session follow the person from screen to screen). Switching to another
  app does not stop it either (Hyperkit 0.18.1 and the app's `audio`
  background mode): the words are there on return. In a silence (a pause
  to think, a muted microphone) it dozes: the edge stops turning and fades
  low, the glyph's glow sinks, the left column's microphone dims, and a
  voice wakes it. Nothing is said in words; a pause is not a fault. A
  chevron beside the microphone (`assets/js/mic_picker.js`, Hyperkit
  0.20.0's `inputs()`/`select()`/`meter()`) chooses which microphone
  hears: the system's by default, or one pinned, which the app keeps and
  hears through whenever it is connected. While the menu is open, each
  input's level moves with what it hears (on a Mac all of them, except
  Bluetooth and an iPhone, which are opened only to dictate). A browser has no engine yet and shows no microphone. A
  browser's Web Speech, Android's recognizer or the server's own engine
  would each be one more entry in `ENGINES`; the person's pick would be kept
  under `loopyard:dictation`.

The Mac app opens several windows, never tabs: ⌘N is a new window, and
⌘-click on a link opens it in one. Each window keeps its own place; all
share one sign-in.

Checked in December 2026 against a demo server. On an iPhone 17 Pro
simulator: Home with the button for the agents, its title and the plus; the
agents pulled in by the button and by a swipe from the left edge; an agent
chosen there takes the screen's place; the gear leads to Settings and Fleet
is pushed over it with a way back; the plus opens the new agent's sheet; a
turn opens as a sheet titled Turn. On an iPad Pro 13-inch simulator: the
left column, no bar at the foot, the plus in the toolbar. The Mac app was
built and launched but not looked at. `pages_test.exs`
holds the declarations. Not yet checked by hand: the password prompt, and two
windows on a Mac.


**How the app's screens perform is measured and kept for agents, while
developing.** In development (and on a packaged server whose `settings.json`
says `"probe": true`) every page says `<meta name="shell:probe"
content="/probe">` (the root layout), so
the native app, from Hyperkit's probe on, sends a report about each screen it
shows every ten seconds: its frames (fps, hitches, hitch time a second), the
phone's thermal state, the page's nodes, decoded picture pixels, layers, DOM
changes a second, and its costliest parts (Hyperkit's protocol, "How a screen
performs"). `POST /probe` keeps them in `probes/reports.jsonl` (`Loopyard.Probes`,
5 MB, then started again); `GET /probe` is the newest report for each page, for
an agent to read with the owner's session. A packaged server sends no meta
by default, and a release build of the app runs no probe at all (Hyperkit
turns probes on only in Debug builds); `"probe_heat": true` draws the hotspots over
the page on the phone. A browser sends nothing.

## Evals

What each row would take to pass, and what has actually been shown. "Real run"
means real Claude Code on this Mac on 2026-12-01, driven through the pages in a
browser at 375 px wide. No real phone has been used yet.

| | Scenario | Status |
|---|---|---|
| E1 | Server development: change a small Rails app, run tests, show a browser screenshot on a phone. Also on an existing Linux server. | **Passed on this Mac. On Linux only a one-message check has run, not E1.** Real run, three messages: the agent made a Rails 8 app in a new folder and ran its tests (2 passing); started the server and showed a phone-sized screenshot taken with headless Chrome; then restyled the page, added a word count with tests (5 passing) and showed a new screenshot. It found by itself that the port it was given belonged to another project's server and used the next one. On Linux (2026-12-02): the file built in a Debian 12 container ran as a runner in a second container that had only Claude Code installed, as an ordinary user; it attached, and an agent made there on the `brad` account ran `uname -sm` through Bash and answered `Linux aarch64`. The account's token came from the mothership; nothing was signed in on that machine. The Rails work of E1 was not repeated there. |
| E2 | iOS: build a SwiftUI app, run it in the simulator, show the screenshot, change it, show again. | **Passed.** Real run, two messages: the agent wrote the app, made its own simulator (told not to touch the ones other work had booted, and it did not), built, installed, launched and showed the simulator's screenshot; then changed the counter and the button, rebuilt and showed the new one. It did not tap the button: nothing it had could tap in a simulator. |
| E3 | macOS: build and launch a native app, show its window. | **Passed without a picture of the screen; a picture of the screen needs one permission.** Real run: the agent built and launched a SwiftUI app. `screencapture` failed, because the app responsible for the runner has no Screen Recording permission (see [What was measured](#what-was-measured)), and the agent said so. Asked to, it had the app draw its own window, title bar included, into a PNG after pressing its button three times, and that showed inline. The Machines page now says when a Mac may not look at its screen and which app to allow. Not done: a run with the permission granted. |
| E4 | Continuity: start a long task, close the browser, reconnect; no lost output, no second execution. | **Passed for a mothership restart.** Real run: the mothership was down about 50 s while Claude finished a command; the answer it printed meanwhile arrived once, from the same process, and the open page reconnected and showed it. Tests cover a dropped link and a killed agent server. Restarting the runner ends its processes; the next message resumes the session (real run). |
| E5 | Account move: two accounts, drain and move mid-task, move while idle, move after a forced stop. | **Passed across two real accounts, with a stand-in for the second one's token.** Real run: four moves of one conversation between the two accounts (between turns with background work, "Move now" mid-command, with a note mid-command), on Sonnet then Opus; the task was finished and the session never had to be rebuilt. See [Resume across accounts](#resume-across-accounts). Tests cover the same moves plus an account out of quota and a session that cannot be resumed. Not done: the second account through its own token, and an account that is really out of quota. |

**A message or a command has an address.** `/agents/:id/items/:item` is the
agent's page opened on one item: the server writes one style rule that marks
it and tells the page to show it instead of the newest. Each of a person's
messages and each tool row carries a `#` that goes to that address, so the
address bar holds the link to send; nothing is copied by script. A sub-agent
or background command still has its fuller page at `/agents/:id/tasks/:tool`.

**A person is their id; the name is only a name.** A person
(`Loopyard.Person`) is given an id when they are let in, and everything
refers to it. The name is asked for once and can be changed on `/hello`;
names are kept apart because people here tell each other apart by them, but
nothing is found or kept by one, so a person who takes a name another gave
up takes nothing else of theirs. Every page gets the person as `@person`
(`LoopyardWeb.Me`, an `on_mount` of the live session), and a rename reloads
that person's pages, told on a topic of their id.

**Who is here is Phoenix Presence.** Each page's left column (`RailLive`)
tracks its person's id with the agent it has open, and shows "Here now":
everyone with Loopyard open, under the name they have now, and the agents
they are looking at. A message sent from the page is logged with the id of
who typed it (`"by"` in the log entry, never sent to Claude) and shown with
the name they have now. Homes from before this were converted once, as the
server started (`Loopyard.Format.PeopleAreTheirIds`). Sharing an agent is
sharing its address.

**The look is a panel of instruments, in daylight.** Linear's structure (a
quiet left column, dense rows, one accent) with the conventions of a flight
deck, so that what a thing is for shows in how it looks. Colour means state
and nothing else: violet is active, green is normal, amber is caution, orange
is waiting for a person, red is trouble, grey is at rest. A label is a
placard (`.placard`: small spaced capitals in mono) and a figure is data
(`.data`: mono, one width per digit). An agent is a strip (`UI.strip`), as on
a controller's board: name, state, particulars, and an edge in its state's
colour. A limit is a gauge marked in tenths (`.gauge`), green until it is low.
Fleet opens with four annunciators that light in their state's colour. Corners
are tight and set once in the Tailwind config, where the app's own surfaces
also live: white with a cool grey beside it by day, near black with a little
blue by night. The brand palette shared with the site is not touched.

**Pages are composed, not assembled.** A page says what it holds in shared
components and writes no class strings for surfaces, muted text, tiles, row
lists, back links, code blocks or the space between sections. The shared
layer is five modules, all imported for every page by `html_helpers`:
`UI` (the frame and controls: `shell` with the page's title and back link,
`focus`, `section`, `actions`, `button`, `field`, `choice`, `setting`,
`segmented`, `icon_link`, `sheet_head`),
`UI.Look` (the one owner of each tone: `surface_class`, `quiet_class`,
`soft_class`, `tone_class`, `lamp_class`, and `note`, `alert`, `text_link`,
`status`), `UI.Display` (ways of showing things: `tiles`, `tile`, `strip`,
`add_tile`, `heading`, `rows`/`row`, `facts`, `code`, `annunciator`, `meter`,
`line_icon`), `UI.Rail` (the left column's parts, which the agents page
is made of too: `rail_top`, `place_list`, `agent_list`, `list_head`,
`agent_row`; `RailLive` holds the data and composes them) and `UI.Words`
(how numbers, times and states are worded). Left by hand, on
purpose: the message box and the agent's right column, each the only one of
its kind.

**A command is shown as what it was.** Every tool call sits in one frame, and
`Chat.Tools` draws the inside by kind: a shell command as a terminal, a fetch
as its link and what was asked of it, a read as the path and lines or the
picture, an edit as before and after, a search as its pattern and matches, a
to-do list as a list, anything else as names and values. Text in a
conversation is one of three sizes. What came back is checked before it is
printed: bytes that are not text are said to be binary, with their size, and
never shown.

**The process has its own page.** `/agents/:id/process` says what is running
(process id, started, memory, children, machine, folder, account, spend) and
is where an agent is stopped or archived. The agent's own page links to it
and no longer carries those buttons.

**A message sent mid-turn waits in Loopyard, not in Claude.** What Claude has
been handed cannot be taken back, so the agent's server keeps a message typed
while a turn runs and hands it over when the turn ends. Until then it shows
in the conversation as waiting, with Remove (it is never sent; the record
keeps a `drop` line) and Send now (handed over mid-turn, as before). With no
connection the message box keeps the text and sends it when the page is back.

**A tool call is a card.** White with a fine edge and a soft shadow, its
heading the size of what is inside it. The terminal follows the page's light
or dark. Claude gives a command's output whole when it ends, so a foreground
command does not stream; a background one has its own page that does.

**Fleet, Accounts and Machines are boards, not tables.** An agent is one
`board` row (a card on a phone, aligned columns on a wide screen) with its
state, a context gauge, memory against the largest agent, spend, and links to
its process, account and machine. An account is a tile with a gauge per limit
window, its spend and its agents as chips. A machine shows load on its cores
and memory split by agent (`breakdown`). The runner reports each agent's
whole process tree (memory, CPU, process count) and the machine's memory in
one `ps` call; a runner started before this reports less and the pages say
only what they were told.

**What each agent takes is measured, and kept for half an hour.** Every ten
seconds, and only while it has processes up, the runner reads the whole
process table once (`LoopyardRunner.Usage`: one `ps -axo
pid,ppid,rss,time,stat` on macOS, about 60 ms for 2,000 processes;
`/proc/<pid>/stat` on Linux, where `ps` gives CPU time in whole seconds and
its `%cpu` is the average since the process started). CPU is the CPU time a
tree used between two reads over the time between, in percent of one core,
as `top` says it; the machine's is every process together. The machine's
load, CPUs and memory (total, used, available) come every time, processes
or not. All of it rides in the `vitals` report as new keys, so the
vocabulary did not move: an older mothership ignores them and a newer one
reads each as optional. The mothership keeps the last 30 minutes in memory
(`Loopyard.Vitals`: `machine/1`, `machines/0`, `agent/1`, with each
machine's headroom, the cores not busy and the memory available), nothing
on disk, and says each report once. A machine's page draws the half hour
for it and each agent on it; beside an agent, one line says what it takes
now and where (`AgentVitalsLive`, its own LiveView, so a report redraws that
line alone). Nothing schedules from it yet.

**Beside an agent the left column is the agents alone.** Fleet, Accounts,
Machines and Ports are left out there, as they are from a phone's
agents page (its gear leads to them): the column is for getting between agents. The mark at its top
leads home, where the places are, and on those pages the column lists them
as before.

**The week is at the top of the left column.** Under the top row, on every
page and in the app's drawer: what is left of the week across every
account and the pool's bar, one stretch per account (`week/1`, which shares
`pool_bar` with the agent's own pool). It leads to the accounts, and is
kept current by the accounts' own announcements. Not drawn with no account.

**What is true everywhere sits at the top of the left column.** Sound, your
own initial (the way to change your name) and the initials of anyone else who
has this Loopyard open, each saying which agent they are on. Alone, only your
own shows. On a phone the Overview lists other people when there are any.

**Sound is chimes.** A chime marks an agent finishing, needing a person, or
going offline. It is the browser's own choice, off until switched on. The
sound output is open only while a chime plays and is suspended after it:
left running, even silent, it holds the machine's speakers open, which was
heard as a faint hum on a Studio Display. Every top bar casts a soft shadow
(`bar_shadow` in `UI`) on what passes under it. A bar on a phone, the
bar of a conversation, the message box and the arrow back to the latest all
lie over what scrolls and let a little of it through, blurred (`glass_class`
in `UI`: the page's colour at 85%, 12px of blur). The bar is laid over the
scroller, not above it, and `pt-bar` keeps the scroller's start clear of it:
the bar's 56px, the safe area, and 44px for each row under the bar
(`under_rows`, the sub-agents going on). A hum
under working agents was tried in the browser (three triangle waves, written
and never listened to) and removed when it was heard: it was bad.

**Aural is a sound to work to, off to the side.** `packages/aural` is its
own application: a slow pad in the manner of Loscil (six voices of a minor
chord, each swelling in and out on its own cycle), made on the server only
while someone listens, and sent to every listener as the same bytes. The
chord fills out as more agents work (`Agents.busy/0`, asked every two
seconds). It is played by a plain `<audio>` element on a page of its own,
`/aural`, with no script, opened in its own tab from the left column's top
bar and, on a phone, from the home page's bar: so it plays on whatever is
done in Loopyard, and on a phone with the screen locked. Loopyard touches
it in four places and nothing else knows it is there: the dependency in
`mix.exs`, one line of `config.exs`, a `forward` in the router (behind the
same door as the pages), and `UI.aural_link`, which draws nothing when the
package is gone. There is no encoder: it is a WAV, 48 kB a second for each
listener. How the stream is dressed so that Safari will play it, and why it
loops every half hour, is in `Aural.Plug`. Loopyard 1's Aural (in history)
had nine tracks and an MP3 encoder through ffmpeg; this is one track.

**An agent's state in the left column is a mark, not a dot.** Loopyard's mark
turning while it works; otherwise a tile in the state's colour with a sign in
it (tick, question, stroke, bars).

**A message sent while a question waits is the answer to it.** The agent's
server answers the open question with the text, so a typed message is never
held behind a card nobody clicked.

**Pictures are packed.** One picture is shown whole, no taller than 320px.
Two or more are a grid of equal squares, three across on a phone and four
wider, each cut to fill its square; each opens whole, in the row to swipe
(`images/1` in `Chat`). What a run of steps made is one such grid for the
run, not a picture a step: a dozen screenshots, each at full size, was a
page of nothing else. Each has a hairline round it, since a dark picture
on a dark page has no edge of its own.

**A picture held in the app pops out.** The link says which file it stands
for (`data-shell-share`, the artifact's address), so the preview Hyperkit
lifts under a finger has two things under it: Open, which is the viewer,
and Share, which hands the file to the system's share sheet without opening
anything. In a browser a held picture is the browser's own business.

**A Mac's window is the page under its toolbar.** The app has the page run
to the top of the window (Hyperkit's `pageUnderBar`), so the left column is
full height, under the window's buttons, and the toolbar has no background
of its own. The page is told the toolbar's height (`--shell-inset-top`,
which `--safe-top` takes in) and keeps every column clear of it. The
toolbar says what a page's bar says, so on a wide window the bar's words go
(`data-shell-chrome="header"`) and its glass stays behind the toolbar
(`bar-band`). The toolbar's buttons click what the page marks, all of it
unseen: the left column's show and hide (`data-shell-item="sidebar"`, a
class on `<html>`), the right column's (`data-shell-item="inspector"`: on a
wide screen it folds away, on a narrower one it is brought in), and the plus
for a new agent (`data-shell-toolbar="only"`, given to builds after 24,
since older ones drew it on a phone's bar too). The columns slide open
and shut by their width alone, in CSS, with what is in them kept at its own
width so nothing in them is laid out again; the toolbar's title starts at
the left column's edge and follows it. The window has no line under its
toolbar, and the bar's glass no edge. Your name opens as a sheet in the app
(a popover hung off the toolbar's title, far from the name). The message box is less
round from a tablet's width up (`--box-corner`): a phone's is as round as
the phone.

In that window a list page shows its name once in the toolbar. The
toolbar's plus adds an item, such as an account or agent. A new agent
starts with the selected account's preferred available model.

Home starts with weekly inference, the last day of activity, machines and
the connection to this device. The space left by the sidebar sets the
layout. A phone scrolls through the cards horizontally. In a tiled window
they form two rows, with room for the charts beside the figures. All four
fit in one row on a wide display.

An agent's toolbar shows its name and status and one control for the model.
Open it to pick a model directly. The checkmark follows the selected
model. The account, effort when available, and machine open in place.
In wide native windows the inspector toggle has its own button beside
the model and settings group. Machine shows the folder and reads that host's
latest CPU, memory and disk usage in place. Additional controls
live under Session settings. The small graph shows hourly token use by this
agent over the last day, across accounts. Any dollar amount is an API
estimate and is marked partial when some tokens have no price.

The browser opens a popover below the control or a sheet on a phone.
Hyperkit takes the same button from the header and presents its
`data-shell-href` page. Both use `LoopyardWeb.Models.model_picker/1`.
The app knows how to present a toolbar item. The server supplies the
resources, their labels and the rules for changing them. The message box
keeps the draft, attachments, dictation and Send.

**The app's pages leave no room for a browser bar.** A page is as tall as
the large viewport and keeps clear of a browser's floating bar by `--bar`,
the difference between the large and the dynamic viewport. In the native
app there is no such bar, and its web view ends where the keyboard begins:
on some iOS versions the large viewport does not shrink with it, `--bar`
became the keyboard's height, and the message box stood that far above the
keys with a blank band under it. The root layout marks the app's pages
(`html.app`, from the user agent, as a home-screen web app's are marked in
app.js): `--bar` is nothing there and the page is pinned to the web view's
own edges. Not reproduced in the iOS 27 simulator, where the two viewports
agree; seen on a phone.

**Nothing on the page is dragged into the page.** A finger that holds a
picture and then moves was lifting it as a system drag, and the message box
lit up to take it: a hold turned into an attachment nobody meant. On a
touch screen the page now starts no drag (`dragstart` in app.js). With a
mouse a picture still drags out to the desktop, but the page's own drag
lights no drop target and cannot be dropped here. Files from outside drop
as before.

**Files dropped on an agent in the left column go to that agent.** The page
goes to it and its message box takes them, ready to send: a bug's
screenshot goes to the agent it is for without opening it first. Dropped on
the agent already open, they are just attached. The row shows the same ring
the conversation does while files are over it. This is script (about twenty
lines in `app.js`): files cannot be sent ahead of the page that will hold
them, so they are carried across the change of page. Without script the row
is the link it always was.

**Pictures can be dropped anywhere on the conversation.** The whole middle
column is the drop target; up to ten go with one message and show above the
message box before it is sent.

**The left column says what each agent is doing.** A lamp in the icons'
column, the name, and a quiet line under it with the state in words.

**`--lan` opens Loopyard to the network with no password.** `loopyard server
start --lan` listens on every address of the machine and asks for no password
unless one was set; the start says that anyone who can reach it is in.
`--bind ADDRESS` still insists on a password. The owner's choice for a network
that is theirs alone, until there is a front door worth having.

**A new agent is a plus beside a group's heading.** The plus by "Agents"
makes one with no group; the plus by a group makes one in it
(`/agents/new?group=…`). There is no button for it in the top row.

**No coloured edge on a card.** A card says its state with a lamp and a word,
never with a stripe down its side.

**Tone separates, lines do not.** Columns, headers, groups of rows, tiles,
tool rows, buttons and the message box are told apart by a fill, not by a
border. The borders left mean something: the dashed tile is an empty place to
add, the flame outline is something waiting for a person, the edge of a
picture is the picture's.

## Known gaps

- **Ports were tried once, with one real agent.** On 2026-12-04, after the
  runner on this Mac was started again, a real Claude (Sonnet) asked to
  start `python3 -m http.server 8765` found `open_port` by itself, was given
  port 4100, and the page loaded through it on `localhost` and the Wi-Fi
  address. Not tried: a real dev server (Rails, Vite, Phoenix with a
  socket), many connections at once, a port outliving a server restart, a
  second machine.
- **Ports carry bytes, not HTTP.** The browser's `Host` is the address it
  used (`studio:4101`), which some dev servers refuse unless told to allow
  it (Vite's `allowedHosts`; Rails' `config.hosts` for a name, not for an IP
  address), and a page that links or redirects to `localhost:3000` sends the
  browser there. Nothing is rewritten.
- **A browser of the person's own gets in to one port by a ticket, then a
  grant** (`Loopyard.Ports.Grants`): Open in browser carries a ticket good
  once for five minutes; the port takes it at `/.loopyard/open` and gives
  that browser a cookie for that port alone, for a day. Anything without a
  session, a pass, a grant or the port open to anyone gets a bare 404.
  Grants are tied to the port's registration id, kept in `grants.json` by
  agent and port, so they outlive Loopyard starting again; they end when
  the port is closed (by the agent, its process ending, or removal) or
  sharing is stopped. Whether anyone may open a port is not kept: it is
  off again after a restart. The app's in-app view of a port is the app's own
  (`PortBrowser`), and an iPhone's "external" link opens Safari's sheet,
  not Safari, until the app says otherwise.
- **The process on a port is what `lsof` saw when it was registered.** A
  server registered before it listens shows "Not known"; one started again
  later keeps the old pid until registered again.
- **From a checkout, the tools are `mix runner mcp`**, which takes a second
  or two to start and would print to Claude's stream if it had to compile
  first (the local runner compiles before it starts, so it does not).

- **Sending on reconnect has not been tried by dropping the connection.**
  Pictures are not kept for a send that waits for the connection. (Remove,
  Send now and sending at the turn's end were tried on a real agent.)
- **The running runner predates the new figures.** Until it is restarted, the
  machine page shows memory per agent's own process and no machine total.
  Restarting the runner ends the Claude processes under it.
- **The new boards were looked at on a desktop and a phone in light only**, not
  on a tablet, a very wide screen or in dark.
- **A foreground command's output does not stream.** Claude sends it whole.
- **An edit shows before and after, not a line-by-line difference.**
- **Dropping a picture on the conversation was checked by its markup, not by a
  real drop** since the target moved from the message box to the column.
- **A name is whatever was typed.** Two people can take the same name, and
  anyone inside can prompt any agent, on whatever account it runs on. Whose
  Claude account an agent may spend is still the owner's to arrange.
- **Messages sent before names existed say nobody typed them.**
- **The second account has no token yet.** Until `claude setup-token` is run
  for it and pasted on the Accounts page, it cannot be used from the product.
- **A move does not change the model.** If the other account cannot run the
  agent's model, the model has to be changed in the same panel first. Nothing
  warns about it, and what Claude prints when an account has no credit for a
  model has not been seen: the second account reported extra usage off for
  lack of credits, yet a one-word Fable turn on it went through.
- **A Mac's own screen cannot be pictured until one app is allowed to.** That
  is a switch only the owner can flip, in System Settings, and the Machines
  page names the app. It is about the Mac's screen and Mac app windows only:
  a web page in a headless browser, the iOS Simulator and an app that draws
  itself are pictured without it, which is how every eval got its pictures.
- **A background command's output shows only while Claude is running on the
  machine.** The runner reads the file only for a process it has, so after
  the agent's process is stopped the page keeps the command, how it ended and
  each time Claude read it, but not the output itself. It is the last 32 kB,
  re-read every two seconds while the page is open, not a stream.
- **A task cannot be stopped from its page.** Stopping is still the agent's.
- **A watch link is for one agent, and shows all of it.** Whoever has the
  link sees the whole conversation, tool output included, every step
  written out (a watcher has no turn page to open a run of steps in). There are still no
  users: a link does not say who is watching, how many are, or when it was
  last used, and there is no link for the fleet page.
- **Spending is counted per account only from records that say which account
  a process started on.** Turns recorded before that was written count toward
  the agent and the total, not toward an account.
- **The fleet page asks every agent every five seconds.** Fine for tens of
  agents on one mothership; not measured beyond that.
- **A daemon outlives its agent.** A program that detaches itself is not in
  the process tree the runner remembers, so it keeps running after its agent's
  process is stopped or moved, and nothing in Loopyard lists it.
- **A runner from before builds were said is updated only when the wire
  version moves** (`unwelcome`, over pinned https, with no previous copy and
  no fallback). Once a machine runs a build that says its build, every later
  one comes over the link and is tried with a way back. A runner built
  before `unwelcome` existed is only shown on the page.
- **Acknowledged means attached once.** A new build that attaches and is
  then broken in a way that ends it later is the program by then: it is
  started again by launchd like any other, and `loopyard.previous` is put
  back by hand (`mv ~/.local/bin/loopyard.previous ~/.local/bin/loopyard`).
- **An idle agent holds an update.** Its process is still running, so the
  machine waits for it (or for Update now) though the portrait says no agent
  is running.
- **Folder suggestions are this machine's.** They list the folders of the
  machine the mothership runs on, whichever machine the agent is for.
- **A process that ends for any other reason is not picked up.** After a runner
  restart or a crash, work that was mid-turn or in the background stays
  stopped until the next message.
- **Permission mode** is not Loopyard's to set yet. An agent runs with the
  machine's own Claude settings; where those ask, the request shows as a card,
  unless the shared settings for coding agents (`Loopyard.AgentSettings`, on
  Machines) answer it: reading and measuring anywhere, and what was always
  allowed. Their always-ask and refused rules go to Claude Code at launch and
  win over the machine's file. Per-machine overrides, drift and a live update
  of a running agent's own rules are not built.
- **No real phone yet.** Safari and the home-screen app were checked in the
  iOS simulator; a desktop dock app was not opened. Reaching it from a phone is `loopyard server password` once,
  then `loopyard server start --bind` with an address the phone can reach.
  That path was checked from this Mac's own network address (refused without
  the password, served with it), not from a phone. Tailscale is installed here
  but was not connected.
- **The packed files have run on this Mac and in Linux containers on it.**
  The macOS file (Apple silicon) carries its own OpenSSL, so it no longer
  needs Homebrew; that was checked by reading what every binary in it links
  to, not on a second Mac. The Linux file (ARM, built on Debian 12) carries
  OpenSSL too and ran on a bare Debian 12; it needs a C library at least as
  new as Debian 12's (glibc 2.36), so not Alpine and not older releases, and
  there is no Intel build. Only the runner was run on Linux, not the server.
  It prints one warning there at start (no `libsctp`), which means nothing.
  Neither file is signed by anyone, and what macOS says about a copy
  downloaded with a browser is untested.
- **Machines link directly, or through the relay when they cannot (phase
  2).** Through the relay is gated by remote access; directly is free. Not
  built: joining a Linux machine with the line (there is no way yet to keep
  its runner going), changing a machine's folders from its page (they are the
  `--path` its runner was started with; the line gives the home folder), and
  placing agents across a pool of machines (each agent is put on the machine
  chosen when it is made). Tether does not tell a listener the address a
  connection came from, so "Direct, from …" is the address the runner says it
  has on the network it dials over.
- **Start at login has not been tried on a real restart.** `server install`
  and `runner install` write launchd agents (`ai.loopyard.local-<port>`,
  `ai.loopyard2.runner`; Loopyard 1 used `ai.loopyard.server` and
  `ai.loopyard.runner`), and the machine page's setting writes, disables and
  enables them. The commands, the files and `bin/live`'s launchctl calls are
  tested against stand-ins for launchd; no agent has restarted a Mac, and
  the first deploy of :4040 through its agent (`bootout`, `bootstrap`) has
  not run on a real launchd. What macOS shows for these agents under Screen
  Recording is still unknown. macOS only.
- **Nothing comes back with nobody logged in.** The agents are per-user:
  after a restart to the login window, nothing of Loopyard runs until
  someone logs in. Automatic login closes that gap where FileVault is off.
- **Ctrl-C is immediate.** For the server nothing is lost: records are written
  as they happen and the runner keeps the agents. A runner started by hand and
  stopped with Ctrl-C does not get to end its agents' process trees;
  `loopyard server stop --agents` and an ordinary `kill` do.
- **A remote runner has no stop command.** `server stop --agents` stops this
  machine's runner only.
- **The folder picker lists folder names** in the owner's home directory to
  whoever can open the page.
- **Signing in from the page has not been finished against Claude itself.**
  The address is read from the real command and a stand-in proves the rest;
  a whole real sign-in has yet to be watched to the end.
- **Only this Mac's own build is handed out** to joining machines unless
  others are put in `downloads/`. (The install line keeps the runner going at
  every login, `runner install`; `LOOPYARD_RUNNER_FOREGROUND=1` runs it in the
  terminal instead.)
- **Chimes need the rail**, so a phone has none. (Aural plays on a phone.)
- **Aural has been measured, not heard.** Chrome played it (4.5 s of sound
  in 5 s), Apple's player played it muted (10.6 s in 12 s, and said it
  could keep up) and Safari in the iPhone simulator played it with its
  clock running; its levels were computed (never clipped, a little louder
  when busy). Its first sound was heard and was bad (two low notes and brown
  noise held steady: a motor); the pad that replaced it has, again, been
  measured and not heard. The loop at half an hour has not been sat through, and it has not
  been tried on a real phone or with the screen locked.
- **"Always shown" covers the agent's page only.** A task's page and a watch
  link still fold tool output.
- **The agent's side column says what it is, not what it has been doing.**
  There is no activity over time yet, and sub-agents and background commands
  are still only in the strip under the bar.
- **A conversation shows its last 400 items**; there is no way to scroll
  further back or search.
- **Some tests are sensitive to timing.** With this Mac's load average near
  1,000 from other work, up to nine runner tests and one mothership test
  failed in a run and passed in the next.
- **In the move panel on a phone** a long account name is cut short when both
  buttons show.

## Deferred

- **An agent over the agents.** One always-running agent that finds, starts,
  stops and reports on the others. Not built. What it would need is already
  one place each: `Agents.list/0`, `Agents.status/1`, `Agents.view/1`,
  `Fleet`, and the calls the pages use to send, stop and move. Giving those
  to an agent as tools is the work; no page logic would have to move.
- **More Loopyard tools.** `loopyard exec` (start a command under the
  runner, with a port and environment given to it) and secrets would go in
  the same MCP server as the port tools. Not built.
- **Who a person is.** There is no user id: a person is a name typed into a
  browser, and the same name on two devices is one person. Ideas for later,
  none chosen: passkeys, or pairing a new device from one already in by a QR
  code. It belongs with the front door (the hosted proxy), not in the server,
  and a name is enough until then.
- **Secrets Claude never sees.** The owner's idea, not built. Claude Code
  will not take a password typed into a conversation, and should not have
  to. With the Loopyard tools in place Claude could ask for a secret by
  name; Loopyard shows the owner a masked box; the value goes from the
  server to the runner and straight into the command's environment or a
  file, never into the conversation, the log, a prompt or another person's
  screen. `loopyard exec` (start a command under the runner with a port and
  environment given to it) belongs with it.
- **Previews behind sign-in.** A proxy in front of an agent's dev server so a
  preview opens from anywhere without being public. Today the link is plain.

- **The hosted service.** The owner's plan for a paid offer: a cloud app
  above all this that does billing, sign-in and proxying. Each customer gets
  a server of their own running Loopyard as it is here, reached only through
  that proxy, which also forwards the dev servers on their machines so their
  running apps open behind the same sign-in. Tailscale would do it and is
  more trouble than it should be. So Loopyard itself stays one owner's
  server with no users and no sign-in of its own (hence `--lan`), and
  identity is the front proxy's to add. How the runner is caught up in the
  forwarding is undecided. Not being worked on.

Other machines (VM, Docker, Fly, Linux); a signed build, an installer or a
Homebrew formula; starting at login; Codex;
tunnels to dev servers; the waiting-on-you inbox and push; automatic account
rotation; a sub-agent tree beyond nested rows; moving an agent between
machines; a guided `claude setup-token` sign-in; a model per account.

**An agent that knows the whole fleet.** The owner would like one agent to talk
to that understands everything going on: which agents exist, where, on which
accounts, what each is doing, and that could start projects. V1 had a special
"chief of staff" agent and its own question tools for this; neither was carried
over, and nothing here depends on them. The likely shape in V2 is an ordinary
agent that has been given a set of Loopyard tools, and more generally agents
as things you start and put tools into. Whether agents should be allowed to
start and stop things on the mothership is undecided. Not being worked on.
(The only question card in V2 is the one that answers Claude Code's own
question tool. It has to exist: the CLI waits until it is answered.)

## Direction: access by keys, not passwords (not built)

Brad's sketch, Dec 7 2026. Nothing here is decided or built; today access is
the network plus the optional password.

- **Open on this Mac without typing an address.** The app registers a URL
  scheme, and the `loopyard` command opens it with the server's address (or
  a local socket), so the app is connected the moment it launches. The app's
  examples say `localhost:4040`, never a LAN address.
- **A grant instead of a password.** What the command hands the app is signed
  by the server and names the server; a client holding it works with that
  server only. A device gets in by being given a grant, not by knowing a
  secret that is typed.
- **Spread to your own devices.** Signed in on one device as you, you pair
  the next (a code the phone scans) and it gets a grant of its own, chained
  from the first. Grants can be revoked one by one.
- **The proxy is what is sold.** Remote access through the app goes through
  our cloud proxy, which only forwards: no data is kept. The server grants
  the proxy the right to carry a user, and each end verifies the other, the
  proxy and the server, by key. The local screens lead to it as the way to
  reach the server from outside.

## Open questions

- Does resume across accounts hold for long sessions and for Fable? (Short
  sessions on Sonnet and Opus: yes.)
- When an agent moves to an account that cannot run its model, should Loopyard
  pick one, ask, or keep a model per account?
- Should a process that ended on its own, mid-work, be started again and told
  so without waiting for the owner?
- When Loopyard runs as a service started by launchd, which name does macOS
  show for it under Screen Recording? (Started from an app or a terminal, it is
  that app.)
- Does the packed file, downloaded with a browser on another Mac, run without
  a quarantine prompt? (It is a script followed by data, not a signed program.)

## Next action

1. Start the runner on this Mac again so its agents get the Loopyard tools
   (it ends the Claude processes under it), ask an agent to start a dev
   server, and open it from the Ports page on a phone.
2. Run `claude setup-token` for the second account, paste it on the Accounts
   page, and repeat one move on that path.
3. Run the packed file on a second Mac, and the Linux one on a real Linux
   server (so far: a container on this Mac). E1 there. An Intel Linux build.
4. Use it for a day of real work.

## How to run

```bash
loopyard server start
```

Then open http://localhost:4040. It starts its own runner for this machine
(log: `~/.loopyard2/runner.log`). Add an account on the Accounts page, make an
agent, send it a message.

| Command | |
|---|---|
| `loopyard server start` | run it here. `--port 4040`; `--home ~/.loopyard2` (accounts, tokens, machines, every agent's record); `--bind ADDRESS` to let other devices in; `--url URL` the address people open it at when a proxy in front speaks https for it (the live connection is taken only from pages of that address); `--ports 4100-4199` where agents' dev servers get a port of Loopyard's own |
| `loopyard server stop` | stop it. Agents keep working and are there when it starts again; `--agents` stops them too |
| `loopyard server install` | keep it running on this Mac: now, at every login, and again if it ends. Takes the flags of `server start`. After that `server stop` starts it afresh, which is how a new file is taken up; its log is `~/.loopyard2/server.log` |
| `loopyard server uninstall` | stop it and no longer start it at login. `--port N` for a server other than the one in `--home` |
| `loopyard server password` | set or change the password every page asks for. Needed before `--bind` |
| `loopyard runner start --url URL --key KEY --link HOST:PORT --relay HOST:PORT --name NAME` | let a server on another machine run agents on this one; the command from Add a machine gives every flag. `--url` is https (plain http only for this machine's own loopback); `--key` is the server's key, kept after the first start, and a different one is refused. `--link` is the server's machine link and `--relay` its address at the relay (kept, and kept current by the server); the runner prefers the first. The first start joins with `--join CODE` and makes this machine's key |

From a phone: set a password, then start with `--bind` and an address of this
machine that the phone can reach (over https: the phone's browser warns about
the certificate until the app checks the server's key, see
`plans/remote-access.md`) (its Tailscale address, its Wi-Fi address, or
`0.0.0.0` for all of them). The start-up message lists the addresses to open.

Another machine: add it on the Machines page, which shows the command to run
there and, once, the join token to paste when that command asks.

**Building the file.**

```bash
mix setup
```

```bash
MIX_ENV=prod mix package
```

That writes `dist/loopyard-macos-arm64` (named for the system it was built
on). On Linux it writes `dist/loopyard-linux-arm64` and needs `patchelf`
installed; it was built in the `hexpm/elixir` image for Elixir 1.20.2 and
Erlang 29 on Debian 12, with the checkout mounted and `MIX_BUILD_PATH` set to
a folder outside it. Copy it to a folder on the `PATH` as `loopyard`. `mix setup` fetches
dependencies for the app and the runner and builds the page assets.

**From a checkout**, without packing: `mix loopyard server start` takes the
same words, and `mix phx.server` runs it with code reloading. In a checkout
where another server holds `_build`, put `MIX_BUILD_PATH=$PWD/_build/dev` in
front.

Tests:

```bash
mix test
```

```bash
cd runner && mix test
```

## The column beside an agent, as of dev.49

Top to bottom: the name, the folder and one quiet line for the model and
effort; the accounts; the usage of the account in use; Settings and Process;
and last, what is running now, because it comes and goes and nothing should
sit under it to be pushed about.

With one account the column shows it as a row (its name, the login noted for
it, a way to its page). With two or more it shows them as a pool
(`UI.pool/1`): how much of the week is left across the accounts that have
been read, a bar with one stretch per account filled as far as that account
is used, and a row per account with what it has left. An account Claude has
refused counts as used up and says "Out"; one never read says "Not read" and
is left out of the figure.

A sub-agent or background command opened from "Running now" keeps the left
column: it sits where the conversation does, with a ‹ back to the agent.

A step's page shows what each of its steps was given and gave back, unfolded:
it is a page for reading what was done. One link folds them, as an option of
the address (`?steps=folded`), so the page still takes no event and someone
watching by a link has the same choice.
