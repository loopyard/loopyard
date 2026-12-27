---
name: loopyard-ship
description: How a Loopyard change reaches the owner's phone: deploying the packed server on :4040, the demo server on :4143, taking a new Hyperkit (Elixir package and app), and a TestFlight build. Load before deploying, releasing Hyperkit, or bumping the app.
---

# Shipping Loopyard

Three repositories move together:

| what | where | branch |
|---|---|---|
| the server (this repo) | a worktree under `.claude/worktrees/` | a `claude/…` branch, fast-forwarded into local `main` |
| Hyperkit (shell + Elixir package) | `~/Projects/hyperkit-split` | local `native-split`, pushed as GitHub `main` |
| the iOS/Mac app | `~/Projects/loopyard/apps-split` | `main` |

`~/Projects/hyperkit` is another session's checkout: never touch it.

## Before any mix command

The packed Loopyard puts its own Erlang on the `PATH`, and mix then fails
with a bootfile error. Drop it first, in the same shell line:

```bash
export PATH=$(echo $PATH | tr : '\n' | grep -v .local/share/loopyard | paste -sd: -)
```

## The server on :4040 (the one the owner uses)

Loopyard is built with Loopyard: the sessions doing the work are reached
through :4040. A build that does not start takes the tool away, so a deploy
always goes through `bin/live`, which makes going back one command:

```bash
MIX_ENV=prod mix package
bin/live deploy          # dist/loopyard-macos-arm64 onto :4040
bin/live deploy --restart  # the same, stopped and started rather than taken as it runs
bin/live status          # what is running, and the builds kept
bin/live rollback        # the build before this one, back on :4040
```

- Wait for `mix package` to exit successfully. It runs `rel/check_runner.exs`
  against the packed executable after writing it. A file in `dist/` alone
  does not prove the checks passed. The check uses an isolated home, no
  accounts, and a fixture for viewed, missing and generated images.
- A successful server restart leaves existing ACP and MCP processes in
  place. Check a fresh session when verifying a runner change. A successful
  tool call alone does not prove an image reached chat. Verify the artifact
  and rendered thumbnail before reporting delivery.
- **A deploy asks the running server first** (`loopyard server take`,
  `Loopyard.Deploy`). A build that changed only our own modules is taken as
  the server runs: links, terminals, agents and forwarded connections go
  on, in about eleven seconds, ten of them a trial. It goes back by itself
  when a callback raises, a page does not answer or a link drops; the
  command then fails and nothing was cut. A build that changed a
  dependency, config, the supervision tree, Erlang, the boot layer or the deploy
  itself is a restart, and the command says which. There is nothing to
  choose, and no flag.
- **When you change what a long-lived process holds** (the keys of its state,
  or how its `init/1` starts): raise `version:` in its `use
  Loopyard.StateVersion`, list the old one in `converts:`, and write both
  `code_change(1, state, _)` and `code_change({:down, 1}, state, kept)`.
  Without them the deploy restarts, which is safe. A new GenServer needs the
  `use` line too; `test/loopyard/state_versions_test.exs` says so.
- **When you change what a file in the home looks like**: a migrate step at
  the end of `Loopyard.Format.steps/0` with `touches/0`, `kept_by/0`
  when a process keeps the file in memory (it then needs a new state
  version), and `undo/1` when going back should keep what was written
  since. The same step runs whether the deploy restarts or not; a snapshot
  is taken first and restored by itself.
- **A loop of our own** (`receive` or `accept` in a function that calls
  itself) takes `:new_code` and calls itself by its module's name
  (`Loopyard.Deploy.Loop`), or it holds the old code for as long as it runs.
- `deploy` keeps every build in `~/.loopyard-releases/` (the last eight),
  starts the new one, and waits for it to answer. If it does not, the build
  before it is put back by itself and the command fails saying so.
- What keeps :4040 going: its login item `ai.loopyard.local-4040` once the
  owner turned Start at login on on its machine page (then `bin/live` stops
  and starts it with `launchctl bootout` and `bootstrap`, and it comes back
  after a restart); until then the job `bin/live` submitted under the same
  name, which does not survive a restart. The first deploy after Turn on
  moves it from that job to the login item. `bin/live status` says which,
  and where the log is (`~/.loopyard2/server.log` under the login item,
  `/tmp/loopyard-4040.log` otherwise). Only the owner turns it on.
- A build can start and still be wrong (a page that crashes, sign-in that
  loops). After a deploy, load the page you changed on the demo, not :4040,
  and tell the owner the way back: `loopyard-live rollback`, from any
  terminal. The script installs itself under that name, so it works when
  the repository or Loopyard itself does not.
- Going back is safe while the records' format has not changed
  (`Loopyard.Format`): an older build ignores records it does not know. A
  change that raises the format needs its own way back, written before it
  is deployed.
- `main` is always what is deployed (there is no stable branch). The
  safety is the kept builds, not a second server.
- The relay's name for it is in the log (`bin/live status` says which file):
  `grep relay: /tmp/loopyard-4040.log` or `~/.loopyard2/server.log`.
  The runner: `tail -1 ~/.loopyard2/runner.log` says attached.

- Tell the other sessions when main moves (`ListAgents`, `SendMessage`): a
  deploy from a branch without the newest main takes that work off :4040.
- Devices stay signed in across a restart, and remote access comes back by
  itself. If the owner is ever shut out, the way in is theirs to run at the
  Mac: `loopyard open`. Never open the links the server prints at start.
- The program from before device sign-in is
  `~/.local/bin/loopyard.bak-before-remote-access`: leave it. Putting it
  back and restarting undoes that change (the records it added are ignored).

- Restarting does not stop agents: they live under the runner and the
  server picks them up again from `~/.loopyard2/agents/<id>/log.jsonl`.
- Existing Codex processes keep the bridge they started with. If an older
  process needs a new bridge, it can ask through MCP `do_action` with
  `action: "restart"`, `value: "now"` and a short reason in `why`. The server
  lists this action even for older clients. It always requires approval,
  ends the current turn, and resumes the same agent with its saved chat.
- After deploying, commit by explicit paths, then fast-forward local main from
  the main checkout: `git merge --ff-only <branch>`. Never push main to GitHub
  unless the owner asks.
- Never deploy another session's work in progress: package only from your own
  worktree, and look at `git status` first.
- Never sign in on :4040 for a test. Use the demo server.
- Never install a LaunchAgent on this machine (`server install`, or Turn on
  under Start at login on a page of a server here), and never run `bin/live`
  deploy or rollback for a test: its launchctl calls are tested with a
  stand-in (`test/loopyard/bin_live_test.exs`).

## The demo server on :4143 (for tests and screenshots)

Every picture of Loopyard (docs, the website, a check of your own work) is
taken here, never on :4040: the owner's Loopyard holds their real agents
and a signed-in session there is theirs alone.

A throwaway home with made-up agents (`demo/`), safe to sign into and break:

```bash
R=$HOME/.ly-rewind
(HOME=$R/home PATH="$PWD/demo:$PATH" nohup ./dist/loopyard-macos-arm64 server start \
  --home $R/state --port 4143 --ports 4240-4259 --path $R/home > /tmp/demo4143.log 2>&1 &)
```

Its agents are under `$R/state/agents/<id>/`. Register the port with
Loopyard's `open_port` tool if the owner should open it.

To sign in to it (it is yours, so its links are yours to open):

```bash
./dist/loopyard-macos-arm64 server link --home $R/state --port 4143   # prints a one-time link
```

`open` instead of `server link` would bring up the owner's own browser.
Use a browser of your own (`agent-browser --session …`) for the demo, and
never the owner's.

## The relay (remote access)

The relay is `~/Projects/loopyard/relay` (private, closed source; deployed
on Fly as `loopyard-relay`, `bin/deploy`). A server is let in by the pin of
its key, which it prints at start and in its log when refused:

```bash
fly ssh console -a loopyard-relay -C "mix relay.grant sha256//…= 'a note'"
```

It attaches within a few seconds. `mix relay.granted` lists, `mix
relay.revoke` takes one off. Changing the relay is outward: ask first.

## Taking a new Hyperkit

1. In `~/Projects/hyperkit-split`: change, `swift test` (Swift) or
   `cd elixir && mix test && mix format --check-formatted` (Elixir).
2. Bump `@version` in `elixir/mix.exs` (and the Swift side if it changed).
   Commit with a message that says what changed for a person, prefixed with
   the version, e.g. `0.33.4: …`. No app names in Hyperkit commits, code or docs.
3. Tag and push. The local branch is `native-split`, so push the ref explicitly
   or GitHub's `main` will not move:
   ```bash
   git tag 0.33.4
   git push https://github.com/hyperkitapp/hyperkit.git HEAD:refs/heads/main 0.33.4
   git branch -f main HEAD
   ```
4. Server: set `tag:` for `:hyperkit` in `mix.exs`, `mix deps.update hyperkit`,
   run the whole suite, deploy.
5. Whenever a Hyperkit Swift change affects Loopyard, ship the Apple apps
   as part of the same release. Xcode Cloud watches the Loopyard apps
   repository's main branch. Publishing a Hyperkit tag alone leaves the
   installed apps on the previous version.

## A TestFlight build of the app

In `~/Projects/loopyard/apps-split`:

```bash
# project.yml: packages.Hyperkit.from: "0.33.4"
xcodegen generate -q
xcodebuild -project Loopyard.xcodeproj -scheme Loopyard -resolvePackageDependencies
# Verify the resolved version and revision match the published Hyperkit tag.
git add project.yml Loopyard.xcodeproj/project.pbxproj \
  Loopyard.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
git diff --cached
git commit -m "Hyperkit 0.33.4: …"
git push https://github.com/loopyard/apps.git HEAD:main   # https: the ssh remote may not have a key here
git update-ref refs/remotes/origin/main HEAD
bin/testflight --wait
```

`bin/testflight` builds in Xcode Cloud and gives the build to the "Team"
group. Verify the run matches the pushed app commit and read the
`given to "Team"` line for both iOS and macOS before reporting delivery.
Report the build numbers. If either is missing, say which step is blocked.

Never commit a local-path `project.yml`, or a debugging driver
(`SimDrive.swift`, `DebugDrive.swift`).

## Order when both move

Hyperkit first (tag pushed), then the server (deploy :4040), then the app
(TestFlight). The server must work with the app already on the phone: the
shell's capabilities are derived (`window.shellBus`), never flagged.
