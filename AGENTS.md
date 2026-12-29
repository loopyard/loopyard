# Working on Loopyard

Loopyard runs Claude Code and OpenAI Codex agents on your machines and accounts.
This repository is the server (Phoenix LiveView) and the runner (`runner/`).
The native app is a Hyperkit shell around these pages
(`~/Projects/loopyard/apps-split`); Hyperkit itself is
`~/Projects/hyperkit-split`. `docs/loopyard-v2.md` is the design record.

## Picking it up again

Several sessions work here at once, each in a worktree under
`.claude/worktrees/`. Before changing anything, reconcile:

1. `git worktree list` and `git branch -vv`: find your branch, and whether
   local `main` already has it (`git log main..<branch>`). Local `main` is
   fast-forwarded from finished branches; it is pushed to GitHub only when
   the owner says.
2. `git status` in your worktree: commit or remove what is yours; leave
   other sessions' files alone (the main checkout has some).
3. Hyperkit: `git -C ~/Projects/hyperkit-split status` and its latest tag
   against the `tag:` in `mix.exs`. The app: `project.yml`'s `from:` against
   the same tag.
4. What runs on :4040 is the last packed build (`~/.local/bin/loopyard`):
   compare with what you are about to change. It gets there only by
   `bin/live deploy`, which keeps every build and puts the last one back if
   the new one does not start (`bin/live rollback` by hand). Loopyard is
   built with Loopyard, so a broken :4040 stops the work: pictures and
   tests are for the demo server, never :4040.
5. Read `plans/` for work agreed but not built.

## Getting in

There are no passwords. A person is the devices they are signed in on
(`Loopyard.People`); a device gets in by a one-time link or by being allowed
from one already signed in. `plans/getting-in.md` maps every flow, its
words and its ways out: read it before touching one.
The app alone also holds a pass (`LoopyardWeb.Pass`, `Loopyard.People.enter/2`):
it signs itself in again at any address that presents this server's key.

- The way back in, always, is `loopyard open` typed on the server's own
  machine. It is the owner's to run: never open or redeem a sign-in link the
  server prints, on :4040 or anywhere the owner uses.
- A page test signs in with `Loopyard.TestSession.conn(build_conn())`, and
  a page has `@person` and `@device` (`LoopyardWeb.Me`). A person is their
  id; the name is only a name: key nothing by it.
- Remote access goes through a relay that is closed source
  (`~/Projects/loopyard/relay`, private). Only its client is here
  (`packages/relay`). Never copy the relay's server into this repository,
  and never push the old `remote-access` branch: its history has it.

## Skills (in `.claude/skills/`)

| skill | load before |
|---|---|
| `ui-build`, `ui-rhythm` | any markup or Tailwind |
| `loopyard-chat-page` | the agent page: conversation, box, turn bar, pictures, Scroll/Composer hooks |
| `loopyard-provider` | inference providers, CLI adapters, capabilities, credentials, handoffs and parity checks. See [prompts](.claude/skills/loopyard-provider/references/prompts.md) |
| `loopyard-verify` | saying a page change works; diagnosing what an agent's screens showed |
| `flow-walk` | a getting-in flow: setup, sign-in, Add a device, invitations, joining a machine |
| `loopyard-ship` | deploying :4040, the demo server, a Hyperkit release, a TestFlight build |

Hyperkit has its own (`~/Projects/hyperkit-split/skills/`): load
`hyperkit-verify` and `hyperkit-ship` before changing it.

## Rules

- **Never sign a device out by surprise.** A device that was signed in
  before a change is signed in after it. `stay_signed_in_test.exs` holds a
  phone's cookies and a server's files as an earlier build left them, and
  fails when a change would turn that phone away (the app's half is
  `StaySignedInTests`). A failure there is not fixed by remaking the
  fixture: stop, tell the owner what breaks and how each device gets back
  in, and go on only with his yes. The same for anything else that could
  sign out or strand a device (the session, the pass, the app's own id,
  the server's key, cookie names, how the app chooses its way).
- **A cluster is one machine made of unreliable nodes.** Sign in and set up
  once, for all of them; never node by node. Any node can vanish at any
  moment: nothing the cluster needs lives only there, and losing one is
  ordinary, not an error ("The model" in `docs/loopyard-v2.md`, with what
  does not live up to it yet).
- **Plain HTML first.** A browser feature before a hook; a hook before a
  workaround. Web pages behave as web pages; anything that should feel
  native comes from the shell, never JS imitating it.
- **Web and native flow into each other.** A person moves from a native
  screen (connecting, a key check) to a page and back without noticing a
  seam: each hands over to the other and says what comes next. They share
  a look as an inspiration and a mood (calm, grey at rest, colour for the
  exceptional, the same words for the same things), not as a measurement:
  a page does not copy a native sheet's metrics, and a native screen does
  not redraw a page. Each is built the way its own platform builds things.
- **Hyperkit stays generic.** Move into it only what any app in the shell
  would want; nothing about agents, ports, people or the relay, and no
  Loopyard name in its code, docs or commits. No feature flags: derive what
  the shell can do (`window.shellBus`).
- **Motion only from real data.** Bars, breathing, counters move because
  something happened. Silence settles, it never warns.
- **Never sign in on the real server for a test.** Use the demo server.
- **Never deploy another session's work.** Commit and package only from your
  own worktree; add files by path.
- **Ask before anything outward:** pushing `main`, the relay, the website.
  Pushing a Hyperkit fix is allowed.
- No users yet: change everything a change touches (docs, app, tests) rather
  than keeping old behaviour alive.

## Done means

1. `mix test` (and `cd runner && mix test` if it changed), `mix format`.
2. A test for what changed, at the level it broke (a page test for a page).
3. Seen working (`loopyard-verify`): WebKit, a phone and a desktop width;
   keyboard and scroll on a TestFlight build.
4. Deployed to :4040 and local `main` fast-forwarded (`loopyard-ship`).
5. Anything that took more than one attempt to find is written into the
   skill it belongs to.
