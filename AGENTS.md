# Working on Loopyard

Loopyard runs Claude Code agents on your machines and accounts, from one page.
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
   compare with what you are about to change.
5. Read `plans/` for work agreed but not built.

## Skills (in `.claude/skills/`)

| skill | load before |
|---|---|
| `ui-build`, `ui-rhythm` | any markup or Tailwind |
| `loopyard-chat-page` | the agent page: conversation, box, turn bar, pictures, Scroll/Composer hooks |
| `loopyard-verify` | saying a page change works; diagnosing what an agent's screens showed |
| `loopyard-ship` | deploying :4040, the demo server, a Hyperkit release, a TestFlight build |

Hyperkit has its own (`~/Projects/hyperkit-split/skills/`): load
`hyperkit-verify` and `hyperkit-ship` before changing it.

## Rules

- **Plain HTML first.** A browser feature before a hook; a hook before a
  workaround. Web pages behave as web pages; anything that should feel
  native comes from the shell, never JS imitating it.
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
