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

```bash
MIX_ENV=prod mix package
cp dist/loopyard-macos-arm64 ~/.local/bin/loopyard.new
~/.local/bin/loopyard server stop; sleep 2      # the old program stops the old server
mv ~/.local/bin/loopyard.new ~/.local/bin/loopyard
nohup ~/.local/bin/loopyard --lan > /tmp/loopyard-4040.log 2>&1 &
sleep 15; curl -s -o /dev/null -w '%{http_code}\n' http://localhost:4040/   # 302
grep relay: /tmp/loopyard-4040.log | tail -1                                 # reachable at https://….loopyard.link
tail -1 ~/.loopyard2/runner.log                                              # attached
```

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
- After deploying, commit by explicit paths, then fast-forward local main from
  the main checkout: `git merge --ff-only <branch>`. Never push main to GitHub
  unless the owner asks.
- Never deploy another session's work in progress: package only from your own
  worktree, and look at `git status` first.
- Never sign in on :4040 for a test. Use the demo server.
- Never install a LaunchAgent (`server install`) on this machine.

## The demo server on :4143 (for tests and screenshots)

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
Two Loopyards opened as `localhost` in one browser share a cookie
(`_loopyard2`; cookies ignore the port) and sign each other out: use a
browser of your own (`agent-browser --session …`) for the demo, and never
the owner's.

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
   git push https://github.com/gbrainio/hyperkit.git HEAD:refs/heads/main 0.33.4
   git branch -f main HEAD
   ```
4. Server: set `tag:` for `:hyperkit` in `mix.exs`, `mix deps.update hyperkit`,
   run the whole suite, deploy.
5. App (only if Swift changed): see below.

## A TestFlight build of the app

In `~/Projects/loopyard/apps-split`:

```bash
# project.yml: packages.Hyperkit.from: "0.33.4"
xcodegen generate -q
xcodebuild -project Loopyard.xcodeproj -scheme Loopyard -resolvePackageDependencies
git add project.yml && git commit -m "Hyperkit 0.33.4: …"
git push https://github.com/loopyard/apps.git HEAD:main   # https: the ssh remote may not have a key here
git update-ref refs/remotes/origin/main HEAD
bin/testflight --wait
```

`bin/testflight` builds in Xcode Cloud and gives the build to the "Team"
group. A build not in a group never reaches the phone.

Never commit a local-path `project.yml`, or a debugging driver
(`SimDrive.swift`, `DebugDrive.swift`).

## Order when both move

Hyperkit first (tag pushed), then the server (deploy :4040), then the app
(TestFlight). The server must work with the app already on the phone: the
shell's capabilities are derived (`window.shellBus`), never flagged.
