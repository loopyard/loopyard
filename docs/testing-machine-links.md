# Testing machine links by hand

How to check, for real, that another Mac joins a Loopyard server as a
machine: directly over a network address, and through the relay. It needs
one Mac; the "other Mac" is a runner with a scratch `HOME`. Never use the
owner's server or its ports, never install a login service (`server
install`, `runner install`), and never print a code, a sign-in link
or a token. Pins are public; codes are not.

Placeholders: `BIN` a packed build (`dist/loopyard-macos-arm64`, copied to
`/tmp/ly/loopyard`), `PORT` a free port outside 40xx (the machine link is
`PORT+2`), `LAN` this Mac's network address, `PIN` the server's key as the
command gives it, `NAME` the server's name at the relay. Check ports are
free with `lsof -nP -iTCP:PORT -sTCP:LISTEN`. The browser is
`agent-browser --session ly --ignore-https-errors`.

```bash
pin() { echo | openssl s_client -connect "$1" ${2:+-servername $2} ${3:+-alpn $3} 2>/dev/null \
  | openssl x509 -pubkey -noout | openssl pkey -pubin -outform der \
  | openssl dgst -sha256 -binary | base64 | sed 's#^#sha256//#'; }
```

## A. Directly, over a network address

1. **Start a throwaway server on the network.**
   `/tmp/ly/loopyard server start --lan --port PORT --ports P1-P2 --home /tmp/ly/srv`.
   Open the printed `localhost` setup link at `https://LAN:PORT/join/…`
   instead (same path), name the owner "Test Owner". Proves nothing yet.
2. **The command at the network address.** Open
   `https://LAN:PORT/machines/new`: the command is there as it opens, and
   the same after a reload or in a second tab. It is
   `curl -sSLk --pinnedpubkey 'PIN' https://LAN:PORT/machines/join/CODE | bash`;
   the script it fetches (fetching does not spend the code) ends in
   `runner start … --link 'LAN:PORT+2' --join CODE`.
3. **The machine link is TLS 1.3 with the server's key.**
   `echo | openssl s_client -connect LAN:PORT+2 2>&1 | grep -E 'Protocol|alert'`
   shows TLSv1.3 and "certificate required" (alert 116): no client
   certificate, no link. `-tls1_2` gets "protocol version" (alert 70).
   `pin LAN:PORT+2` equals `PIN`. Repeat for every address the Mac has.
4. **Ask, then allow.** In a scratch home, the line exactly as shown, with
   only the foreground switch in front:
   `mkdir /tmp/ly/m1 && cd /tmp/ly/m1 && HOME=/tmp/ly/m1 LOOPYARD_RUNNER_FOREGROUND=1 bash -c "<the line>"`.
   It downloads, then prints "Asking to join NAME" and "This Mac's key
   ends  XXXXXXXX", and waits. Add a machine's step 2 shows the card by
   itself: one line of facts with "Direct, from LAN", and one quiet line
   with the same ending; so do Machines, the column, and on a phone the
   row over Home. Until Allow, `pin` of nothing changes and a runner started with
   that key is refused at the link. Press Allow: the terminal says
   "Allowed. …" within a second, its log `attached to LAN:PORT+2, directly`,
   and Machines "Attached · Direct, from LAN". Again in a fresh home and
   press Not mine: "Not allowed. Nothing was added …", the `rm -r` that
   removes it, exit 1, no `asking.json` or `machine.pem` left. Again and
   let it run out (in a test server, edit `machine_requests/<id>.json`'s
   `expires_at` into the past and restart it): "Nobody allowed this Mac
   within the hour".
5. **Strangers are refused.** A runner home holding a self-made machine
   certificate (`openssl req -x509 -newkey ec …`, written as
   `.loopyard-runner/machine.pem`: certificate, key, certificate) gets
   "the server did not accept this side's proof". A runner given a wrong
   `--key` with an unspent code prints "did not prove it holds the server's
   key …; nothing was sent to it", and the code still fetches (200). Pointed
   at `openssl s_server -msg` holding another key, it closes after the
   handshake with only `close_notify`: the code never crossed.
6. **Nothing readable on the wire.** Capturing needs root; instead put a
   byte-copying TCP proxy on `127.0.0.1:Q` in front of `LAN:PORT+2`,
   start the runner with `--link 127.0.0.1:Q`, send an agent a message
   with a unique word in it, and `grep -a -c` the copied bytes for that
   word, the machine's name and the agent's answer: all zero.
7. **An agent works there.** Agents need an account; for a stand-in,
   write an account with a token that is not real into
   `/tmp/ly/srv/accounts/` (as `demo/seed.py` does), restart the server,
   and start the runner with `demo/` first on its `PATH`. Claude Code
   prefers the `claude` on the `PATH`; without that the real one runs and
   answers 401. Make an agent on the machine in
   `/private/tmp/ly/m1/code/docs` (the real path: `/tmp/…` is refused as
   outside the folders), send a message: the `docs` scene answers, serves
   `code/docs/site` on 8000 and registers it. Ports shows it "Opens at
   LAN:P1"; Open in browser shows the page; `curl -sk https://LAN:P1/`
   without the ticket is 404.
8. **It comes back by its key.** Kill the runner and start it again
   without `--join`:
   `HOME=/tmp/ly/m1 /tmp/ly/m1/.local/bin/loopyard runner start --url https://LAN:PORT --key PIN --link LAN:PORT+2 --name NAME --path /private/tmp/ly/m1`.
   It attaches with no new line. A server restart is picked up in about
   ten seconds. Running the first line again prints the server's own words:
   "That command does not work any more: a line works once, for an hour."
8b. **Removed, it is told.** With the runner in the foreground, press
   Remove machine on its page: the terminal says "NAME removed this Mac.
   Nothing of Loopyard runs here now…" with the `rm -r` that removes it,
   and exits 0; `machine.pem` is gone. Started again without `--join`, it
   says "This Mac is not a machine of any Loopyard" and exits. Do not run
   `runner install` or `runner uninstall` for this on a Mac you use: the
   launchd half (taking itself off at login) is in the unit tests.

8c. **Start at login, by hand.** With the runner in the foreground, its
   page's This machine shows "Start at login · Off" and, in amber, "Started
   by hand in Terminal; it will not come back after this Mac restarts." Do
   not press Turn on on a
   Mac you use: it writes `~/Library/LaunchAgents/ai.loopyard2.runner.plist`
   for real. The launchd half (on, off, already on, by hand, a checkout)
   is in `runner/test/login_test.exs` against a stand-in, and the page's
   other states in `start_at_login_page_test.exs`. Read-only, the facts can
   be checked against the Mac: `launchctl print gui/$(id -u)/ai.loopyard2.runner`
   (exit 0 when loaded), `launchctl print-disabled gui/$(id -u)`,
   `defaults read /Library/Preferences/com.apple.loginwindow autoLoginUser`
   and `fdesetup isactive`.

   **On a real Mac (the owner, once).** On a joined Mac installed with the
   line (not foreground): its page says On. Turn it off: the page says Off
   at once, and the runner keeps running (`launchctl print-disabled` lists
   `ai.loopyard2.runner => disabled`). Restart that Mac and log in: the
   machine stays away, and the page says No runner is attached. Start it on
   that Mac with the Add a machine line; it attaches and the page says On
   (installing turns it on again). Then restart once more with it On: it
   comes back after login, by itself if automatic login is on.

8d. **The server adds itself.** A throwaway packed server started by hand
   (a free port outside 40xx, a /tmp `--home`, `env -u XPC_SERVICE_NAME`)
   shows the same amber line on its own machine's page; opened, the row
   says "Turned on, it starts at every login from the next one…". Do not
   press Turn on on a Mac you use: it writes
   `~/Library/LaunchAgents/ai.loopyard.local-<port>.plist` for real. The
   agent's content per start mode is in `server_self_add_test.exs`, the
   page's states in `start_at_login_page_test.exs`, and `bin/live`'s
   launchctl calls (no agent, agent loaded, the move from a submitted job,
   a failed health check) in `bin_live_test.exs`, all against stand-ins.

   **On the owner's Studio (the owner, once).** On :4040's own machine page,
   Start at login says "Started by loopyard-live… it will not come back
   after this Mac restarts". Turn on: it says On, "It starts at the next
   login; until then loopyard-live keeps it running, and its next deploy
   hands it over." `launchctl print gui/$(id -u)/ai.loopyard.local-4040`
   still says "(submitted by"; the plist is there. The next `bin/live
   deploy` removes the submitted job and bootstraps the agent: `bin/live
   status` says "Kept by its login item", `print` shows the plist's path,
   and the log is `~/.loopyard2/server.log`. Restart and log in: :4040
   answers without anyone starting it, and `bin/live status` and `deploy`
   keep working. Turn it off on the page to undo (it keeps running until
   the next restart; `bin/live` goes back to its own job at its next
   deploy).

## B. Through the relay

Needs a server with remote access on. Use the same home, started without
`--lan`, so the machine link is on loopback and nothing else can reach it.

9. **Turn remote access on** at `http://localhost:PORT/remote`. It names
   the server `NAME.loopyard.link`.
10. **The relay carries it sealed.**
    `pin NAME.loopyard.link:443 NAME.loopyard.link loopyard.wire` equals
    `PIN`, and `openssl s_client … -alpn loopyard.wire` shows TLSv1.3,
    `ALPN protocol: loopyard.wire` and the server's own self-made
    certificate (`CN=Loopyard`), not the relay's or a public authority's.
11. **Join through the relay.** With browser access off, a browser at
    `https://NAME.loopyard.link` gets "Open this in the Loopyard app"; the
    app is the way. To stand in for it, give the browser the app's user
    agent (`--user-agent "… LoopyardShell/140"`) and open a `server link`
    path at the relay name (test-only). Add a machine there; the fetched
    script has `--relay 'NAME.loopyard.link:443'` and no `--link`. Join in
    a scratch home as in 4: `attached to NAME.loopyard.link:443, through
    the relay`. Machines: "Attached · Through the relay". An agent there
    answers; Ports says "Opens at: In the Loopyard app". Restart the
    runner with `--relay` instead of `--link` (8): it attaches again.
12. **Direct is preferred.** Restart the server with `--lan`. A machine that
    joined directly learns the relay as it attaches (`the server is reached
    through the relay at …`). Put the proxy of 6 in front of its link and
    stop the proxy: after 15 s `cannot reach … directly; linking through the
    relay`. Start the proxy again: within a minute `answers directly again;
    leaving the relay`. The proxy is test-only; it stands for a network
    the Mac leaves and comes back to.
13. **When remote access ends.** End the server's remote access. The relay
    lets it go at once (`relay: not attached: … not let in at this relay`),
    the relayed machine's link drops (`link down`, once, then quiet) and
    Machines shows it "Offline". The server's own gate ("Through the relay
    needs remote access", `refused`) is only reached while the relay still
    carries the server but nothing on the server covers machines (an owner
    unpaid for more than three days, a member's subscription only); it is
    covered by `test/loopyard/machine_link_test.exs` ("only while remote
    access is paid for").
14. **Clean up.** Turn remote access off (Leave it off), confirm
    `settings.json` has `"remote": null` and `NAME.loopyard.link` no
    longer answers; `server stop --agents --home /tmp/ly/srv`, kill the
    scratch runners, close the browsers, remove `/tmp/ly`.

## C. A machine taking the server's build

The machine updates itself over its link, tries the new program and goes
back by itself when it does not prove itself (`LoopyardRunner.Upgrade`,
`docs/loopyard-v2.md`, "Builds, updating, falling back"). By hand on one
Mac, in the foreground, with no login service:

15. **Builds that differ.** `MIX_ENV=prod mix package`, then copies of
    `dist/loopyard-macos-arm64` that differ only in their launcher's
    header: another `id="…"` (so it unpacks apart and says another build),
    and for the broken ones one line in place of `set -eu` that changes
    only `runner`: `set -eu; [ "${1:-}" = runner ] && exit 3` (ends as it
    starts) or `... && exec sleep 100000` (runs, never attaches). The line
    count must not change (the payload starts at a fixed line). `version`
    still works on all of them, so each passes the check before the
    switch, as a real broken build could.
16. **A server and a machine.** As in A, with the server's `XDG_DATA_HOME`
    in `/tmp` too (so nothing unpacks in your own `~/.local/share`). Join a
    scratch home, stop that runner, and keep it going the way launchd would:
    a loop that starts `HOME=<scratch> <scratch>/.local/bin/loopyard runner
    start … --link 127.0.0.1:Q` again three seconds after it ends, with
    `XPC_SERVICE_NAME=ai.loopyard2.runner` (how a runner knows something
    restarts it). Q is a small proxy in front of the machine link that slows
    what comes down to about 3 MB/s and can cut one connection after 8 MB.
    Restarting the proxy makes the runner attach again, which is when the
    server offers its build.
17. **Update, with an agent.** Put build B at `<server home>/downloads/loopyard-macos-arm64`
    with a stand-in agent running on the machine (an account with a token
    that is not real, as `demo/seed.py` writes one, and `demo/` first on
    the runner's `PATH`). The page says "Updating to B (60%)", then "Update
    ready, waiting for 1 agent" with Update now; its confirmation says the
    agent on that Mac will be stopped. Press it: the runner says
    "stopping to start build B", the loop starts it again, it attaches and
    "the server acknowledged build B". `loopyard` is B, `loopyard.previous`
    the build before. The agent says "The agent was no longer running on
    the machine. The next message starts it again" and answers the next
    message with its conversation.
18. **A build that ends as it starts.** Serve the `exit 3` build: it is
    taken, switched to, ends (status 3), and the next start prints "the new
    program did not prove itself; this one runs instead". The page says
    "Update failed, went back to B: it stopped before the server
    acknowledged it" in amber with Try again. Restart the proxy: offered
    again, it is not taken (no "taking" line).
19. **A build that never attaches.** Serve the `sleep` build: while it is
    away the page says "Updating to …" with the three minutes, the header
    "Updating" in grey; after 180 s the watch ends it (the loop sees status
    143), and the page says "… did not acknowledge it within 180 seconds".
    The watch's shell is a child of launchd (`ppid 1`), not of the runner.
20. **Cut and resume.** `touch /tmp/…/cut`, offer another build and
    restart the proxy: the proxy cuts after 8 MB; `loopyard.next.part`
    stays at its last whole part (7,864,320 bytes = 30 parts) and grows on
    from there after the runner attaches again, and the build is taken and
    acknowledged.
21. **A deploy.** Restart the server on a new build with no downloads
    file: the machine attaches, is offered the server's own build, and is
    on it within a minute.

**On a real Mac with the login service (the owner, once).** The above
stands in for launchd with a loop; launchd's own restart, its throttle and
what it does to a job's process group are not in it. On a Mac joined with
the line (Start at login On): deploy a new server build (`bin/live
deploy`). Within a minute of it attaching the Mac's page says Updating,
then nothing, and What it is shows the new build. On that Mac:
`ls -l ~/.local/bin/` shows `loopyard` (0700, new) and `loopyard.previous`;
`launchctl print gui/$(id -u)/ai.loopyard2.runner` shows one run since,
`tail ~/.loopyard-runner/runner.log` says "the server acknowledged build
…". If it falls back, the page says why in amber; on the Mac
`cat ~/.local/bin/loopyard.refused` has the build, its hash and the reason,
and `runner.log` the lines around "did not prove itself". To put the
previous program back by hand: `mv ~/.local/bin/loopyard.previous
~/.local/bin/loopyard`, then `launchctl kickstart -k
gui/$(id -u)/ai.loopyard2.runner`.

## D. The kernel

The installed program boots a kernel that runs the runner as a bundle
(`docs/loopyard-v2.md`, Kernel). The machine link is `PORT+2` and the
kernel link `PORT+3`; with `--lan` both listen on the network. As in C,
everything runs in the foreground with scratch `HOME` and `XDG_DATA_HOME`,
the shell loop of 16 standing in for launchd.

On this Mac a shell cannot stand in for launchd's `XPC_SERVICE_NAME`:
set by the loop, it reads `0` inside the program, so a runner never
believes something restarts it and says "it is tried the next time this
runner is started" instead of stopping itself. End the runner's VM
(`pkill -f 'beam.smp.*-home <scratch> '`): the loop starts it again,
which is what launchd does after the runner stops itself.

22. **A fresh join runs the kernel.** Join a scratch home with the line
    (4). While it asks, the terminal shows no kernel line beyond "kernel:
    running … from disk" (the seed the program carries) and the kernel
    dials nothing; `machine.pem` holds the key whose ending the terminal
    shows. Allow: within a second "kernel: linked to LAN (direct)", then
    the runner attaches. The page says "Running 2.0.0-dev (hash)" and
    under it "Kernel xxxxxxxx · software …". An agent there answers.
23. **A bundle while idle, and while an agent runs.** Cut a bundle from
    the unpacked release under another name (`Keel.Bundle.cut/3` with the
    `Loopyard.Bundle` options) and start the server with
    `LOOPYARD_BUNDLE=<it>`. With an agent's process running the page says
    "… is ready, waiting for its agents to finish" with Update now; press
    it: "trying", "was called good" within a second, and the agent answers
    its next message. With nothing running it is taken by itself.
24. **A bad bundle.** Cut one whose entry is a module that is not there
    and offer it: "went back to …: its entry raised UndefinedFunctionError"
    within a second, and the page says so in amber with Try again; Try
    again fetches and goes back again; a good one offered again is taken.
25. **Server away, machine restarted.** Stop the server and restart the
    machine: "kernel: running … from disk", then waiting. `runner mcp`
    with the machine's folder answers a ping in about 300 ms and `runner
    acp` runs its agent, both from the bundle on disk with no server.
26. **From 5d83e59c.** Join a scratch home with that program (copied
    from `~/.loopyard-releases`, run as `runner start … --join CODE`)
    against a server of that build, then start the server on this build:
    the runner takes it ("taking it over the link"), and after a restart
    the new program boots the kernel and "the server acknowledged build
    …". With a broken program in the server's `downloads/` (15) instead:
    status 3, "the new program did not prove itself", and the page says
    "Update failed, went back to …" in amber. A machine already on a
    kernel of another build is offered the program, not a bundle, and
    moves the same way.
27. **Before 5d83e59c.** The oldest packaged runner joins and its agent
    answers; nothing is offered to it.

## In the automated suite

What the checks above prove by hand, the suite proves on every run
(`LOOPYARD_TEST_PORT=… LOOPYARD_RELAY=/nonexistent mix test`, and
`cd runner && mix test`). Each runs the real runner and server code on
loopback.

| test | proves |
|---|---|
| `machine_link_security_test.exs`, "no clear text on the wire" | A proxy that keeps every byte (`test/support/recording_proxy.ex`) sits between the runner and the machine link, directly and to the relayed listener. A machine named with a marker, an account token holding it (in the agent's environment, and echoed back by the stand-in), a message, a file and a forwarded port's bytes all cross: none is in the recorded bytes either way, as is or as base64. Every connection opens with a TLS record whose ClientHello offers TLS 1.3 alone. The join (`LoopyardRunner.Join`) through the same proxy to the server's https listener: the code and the name are not readable. |
| same file, "doors that stay shut" | A TLS 1.2 client is refused; a client with no certificate is refused; plain bytes to the link get no answer in kind; a server with the wrong key is shown no client certificate and no application bytes. |
| same file, "nothing offers TLS older than 1.3", and `ports_test.exs` | No listener or client in the source names an older TLS than 1.3, except the loopback proof shown to the certificate authority; a forwarded port refuses a TLS 1.2 visitor. |
| same file, "plain http" | At a network name over plain http the server gives no join script with the code, no join and no build. The plain-http guide serves its one page for an asking code, no cookie, and a 404 or 410 for anything else (a code included). |
| `no_clear_text_test.exs` | Every place in the code that listens or dials is listed with why it is safe; a new one fails until looked at. The machine links are `transport: :tls` and only the socket file is `:local`. On a network address plain http listens on loopback only. |
| `machine_link_test.exs` | A wrong key never sees the machine's certificate (and the right one does); a client with a machine's certificate but not its key is refused; a key no machine joined with is refused; two joins racing on one code make one machine; a removed machine's runner is told, says "<Loopyard> removed this Mac." once and dials no more, and the program is handed the server's name to stop by; a key the server does not know is said once in plain words and asked after only slowly; a key given to another machine lets the old holder go; a slow connection is let go 5 s after it came, directly and through the relay; remote access lapsing lets relayed machines go. |
| `relay_client_test.exs` | The server's end of the relay hands on at most 32 visitors at once. |
| `ports_test.exs`, "from another address the door speaks TLS" | A forwarded port reached from another address speaks TLS with the server's key first; plain http from there gets no answer. |
| `runner/test/upgrade_test.exs` | A program taken a part at a time is checked against the hash before it is made runnable or run; one part at a time, none over 256 KB; a cut resumes from the last whole part, and a part file for another build is not; a link at the part file or where the new program goes is not written through; a part file another made, or open to others, is started afresh; nothing changes in a folder others can write or through a link at the program; the records are 0600, a link or a large or non-text one is no record, and only known keys are read; promotion keeps the old program; a refusal is remembered by hash. |
| `upgrade_trial_test.exs` | The real launcher, packed as `mix package` packs it, around a stand-in Erlang: a new program that ends at once is gone back from at the next start, once, under five restarts; one never acknowledged is ended at its deadline and gone back from; one killed mid-trial is gone back from, and the old watch leaves the next trial alone; one acknowledged takes the place with the old kept and the watch doing nothing; a switch cut short is finished; only `runner start` tries; a missing program is refused. |
| `machine_upgrade_test.exs` | Over the real link: a machine on another build takes the server's, stages it and stops to switch when idle; on the server's build nothing is offered; with a process running it waits and says how many, switching when it ends, or at once on Update now; a refused build is said and not taken until Try again; another build than the one refused is taken; a build on trial is acknowledged and becomes the program; a 24 MB transfer cut on the wire resumes and arrives whole; a runner with no build in its hello is sent nothing new; the offer is by size and hash; a runner on trial is told it is good. |
| `machine_link_security_test.exs`, "a machine's program" | Parts go only to a machine let in by its key on the link (direct or relayed), never to a run turned away or the local runner, and only of a build held here; a runner with another server's pin takes nothing; bytes that do not match the link's hash are not kept, not run, and refused; what is staged is 0700/0600 and a link at the staging paths is not written through. |
| `machine_update_page_test.exs` | The build in What it is; the update line only when there is something to say, calm while taking or switching, Update now with the agents it stops (one or many), Updating rather than Offline while it is away switching, failure in amber with Try again, ready for a start by hand, and nothing to press for a member. |
| `runner/test/fetch_test.exs` | Held to a key, the runner sends nothing over plain http (a fake listener receives zero bytes), for a fetch, a download and a join. |
| `pages_test.exs` | A member cannot make a command, re-key or remove a machine, nor allow or turn away one asking (and sees it waiting for an owner); Add a machine shows its command as it opens, the same one on reload, in two tabs and for a reconnect, at Allow when reopened while its Mac asks, a new one once answered, and replaces one that ran out by itself; the request is one line of facts and one quiet key line, no tiles, and Allow moves it on to joined with Start an agent, which opens the form on that machine at `~/` with its box taken and the one line that the project must already be there; a machine asking is the column's row over a phone's Home and places; one name on Home, the column and Add a machine; a removed machine is said at the top of the list; a hostile Host is only ever text in the join script; the script cut short runs nothing. |
| `machine_link_security_test.exs`, "a machine is allowed by hand" | An unallowed key is refused at the link, is no machine and learns only that it waits (and only with both its code and its key); Allow lets in the key that asked and no other; a second key with the same code is turned away; Not mine is heard and keeps nothing; a request runs out after an hour; a member cannot allow or refuse; at most ten ask at once; the wait is held, not hot, and ends at once on an answer; a line to set a machine up again asks too. The join over https through the recording proxy: asking, waiting and the Allow cross with nothing readable. |
| `kernel_link_security_test.exs`, "no clear text on the wire" | The kernel as `LoopyardKernel` starts it (`Keel.Node`, a folder of its own) dials the kernel link through the recording proxy, directly and to the relayed listener, and fetches a bundle named with a marker: the marker is not in the recorded bytes, no 32-byte run of the bundle is, every connection offers TLS 1.3 alone, and nothing of the machine's private key is in the log. The bundle carries an application the server's VM has, and is declined. |
| same file, "doors that stay shut" | On the kernel link a TLS 1.2 client is refused, a client with no certificate is refused, plain bytes get no answer in kind, one address holds at most 16 connections, and a server with the wrong key is shown no client certificate and no application bytes by the real kernel. |
| `kernel_link_test.exs` | A kernel is offered the server's bundle and its parts reassemble to the offered hash; `:keep` when it runs that bundle or the server has none; hellos, parts and steps out of the contract's bounds are not understood or dropped; steps reach `Loopyard.Kernels`; a bundle on trial is told good only once the runner says it runs it; a retry is offered once, when asked; a kernel gone shows as away; an unknown key is refused; through the relay it is served alike, and not at all while remote access is unpaid. |
| `bundle_test.exs` | Cut twice from one build, the same bytes; the manifest names the runner and its libraries less the kernel's, the entry, the wire version and the kernel build the beams on disk make (equal to the loaded kernel's); protocols consolidated; served parts are the bundle. |
| `kernel_pages_test.exs` | Each state in one line on a machine's page and in the list, amber only for went back and did not take; waiting with Update now, went back with Try again; live as it changes, "Waiting to hear from" when gone; the server's own bundle named; no line without a kernel. |
| `keel/test` (`cd keel && mix test`) | Generic, with an example mothership and bundle: the contract's guards; the store (atomic installs, modes, links, a hostile manifest, a bundle too large refused before unpacking, a leftover trial rolled back, refusals kept, a file made only if absent); the transfer (hash mismatch, cut and resumed, links); the loader (the consolidation traps, no application, module or non-protocol the kernel has, the code path confined); the node (first boot, waiting for idle and Update now, a crash goes back and is not fetched again until a retry, the health gate, a bundle for another kernel not offered, runs from disk with no mothership, the seed, dialing only once the host gives a way); the mothership (keep, run, refused, parts in range, a progress flood thinned); one-shot commands from disk; no options in a dial's error. |
| `kernel/test` (`cd kernel && mix test`) | Loopyard's layer: what it reads of the runner's command line and folder (a link or a large file is not read), the ways (the kernel link beside the machine link, the relay by ALPN), none for the server's own runner, none before the machine is one and no key made, two making the key at once hold one. |

## Results

| date | check | result | seen |
|---|---|---|---|
| 2026-12-19 | 3 TLS, key | pass | TLSv1.3, TLS_AES_256_GCM_SHA384; pin equal to the line's on both network addresses; TLS 1.2 refused (alert 70) |
| 2026-12-19 | 3, 5 strangers | pass | no certificate: alert 116; self-made certificate: proof refused; wrong pin: "nothing was sent", code still 200; impostor saw only close_notify |
| 2026-12-19 | 6 wire | pass | 22 kB through the proxy, 0 hits for the message, machine name or answer, 7.97 bits per byte |
| 2026-12-19 | 4, 7 direct, agent, port | pass | "Direct, from 10.0.1.77"; stand-in agent answered; port 8000 opened through the server's port, 404 without a ticket |
| 2026-12-19 | 8 back by key, line reused | pass | reattached by key after runner and server restarts (about 10 s); second use 404 |
| 2026-12-19 | 10 sealed through the relay | pass | relay name showed the server's own certificate, pin equal, ALPN loopyard.wire |
| 2026-12-19 | 11 join through the relay | pass | line had only `--relay`; "Through the relay"; agent answered; restart reattached |
| 2026-12-19 | 12 prefer direct | pass | learned the relay on a direct attach; fell to the relay 15 s after direct stopped; back to direct 34 s after it returned |
| 2026-12-19 | 13 remote access ends | pass, by the relay | server dropped by the relay within 2 s; relayed machine "Offline", not "needs remote access"; the server's own gate seen only in tests |
| 2026-12-19 | 14 cleanup | pass | name released, everything stopped and removed |
| 2026-12-19 | 4 ask, then allow (direct) | pass | Terminal and card showed the same key ending; card live on Add a machine, the Machines list and the column; Allow attached within a poll; member saw "Waiting for an owner to allow it." |
| 2026-12-19 | 4 Not mine | pass | Terminal said nothing was added and exited 0; no asking.json or machine.pem left; the request left every page |
| 2026-12-19 | 4 request runs out | pass | expiry set into the past and the server restarted: "Cannot reach ... just now", then the run-out words; nothing left asking |
| 2026-12-19 | 8 command reused | pass | the server's own words printed ("That command does not work any more ..."), exit 1 |
| 2026-12-19 | upgrade | pass | a machine joined by the earlier build reattached by key with no new command; the wire is unchanged |
| 2026-12-19 | 2 command at open | pass | there as the page opened; the same after a reload and in a new tab at another width; a new one only after the first was used |
| 2026-12-19 | 4 one-glance card, phone row | pass | one facts line and one quiet key line, no tiles; the row over a phone's Home within a second of Terminal asking; a member saw it waiting |
| 2026-12-19 | 7 start an agent | pass | Start an agent on the Mac opened the form on it, box taken, caret after the path; the stand-in agent answered there |
| 2026-12-20 | 17 update with an agent | pass | B taken over the link (24 MB through the 3 MB/s proxy in 13 s), waited for 1 agent, Update now stopped it; acknowledged 2 s after the restart; `loopyard` = B (0700), `loopyard.previous` = A; the agent answered its next message with its conversation |
| 2026-12-20 | 18 ends as it starts | pass | status 3, then "did not prove itself; this one runs instead"; amber line with Try again; offered again on reattach, not taken |
| 2026-12-20 | 19 never attaches | pass | "Updating" in grey while away; ended at 180 s (status 143); back on B with "did not acknowledge it within 180 seconds"; the watch's shell had ppid 1 |
| 2026-12-20 | 20 cut and resume | pass | cut after 8,016,555 bytes down; the part file stayed at 7,864,320 and grew on from there; taken, acknowledged |
| 2026-12-20 | 21 deploy | pass | server restarted on a new build; the machine was offered it as it attached and acknowledged on it 6 s after its restart |
| 2026-12-19 | 8b removed, unknown | pass | removed while attached: "Mac Studio removed this Mac.", key gone, process ended; started again: "not a machine of any Loopyard", exit 1; removed while away, started again: one plain line, no Tether line |
| 2026-12-20 | kernel, for real | pass | a throwaway server (5830, kernel link 5833) and a kernel release with a scratch home: checked in, fetched 1,049,429 bytes, ran the runner, the demo agent answered; a new bundle taken after only the server restarted; a bad bundle went back by itself and the page said so in amber; server stopped and kernel restarted ran the last good bundle from disk (`/tmp/kern-terminal-*.txt`) |
| 2026-12-20 | 26 from 5d83e59c | pass | joined on a 5d83e59c server; server restarted on this build; the runner took it in 13 s, and after a restart the kernel ran its seed and the server acknowledged the build 10 s after the start; a second 5d83e59c machine did the same after first going back from a broken program (status 3, amber "Update failed, went back to 2.0.0-dev-241f1eb889a0") |
| 2026-12-20 | 26 a new kernel | pass | a machine on an earlier kernel (20f5949a) was offered the program, not a bundle; it went back from the broken one, then took the good one: the new kernel (3193a4f1) declined the old bundles on disk and ran its seed |
| 2026-12-20 | 23 bundle | pass | waited with one agent's process running ("… is ready, waiting for its agents to finish"); Update now switched in under a second; the agent answered its next message; a broken bundle was later taken while idle |
| 2026-12-20 | 24 bad bundle | pass | "went back to 502176f3: its entry raised UndefinedFunctionError" in amber with Try again; Try again fetched and went back again; the good one offered again was taken |
| 2026-12-20 | 25 server away | pass | machine restarted with no server: ran its good bundle from disk; `runner mcp` answered in 318 to 425 ms, `runner acp` ran its agent |
| 2026-12-20 | 22 fresh join | fail, fixed, pass | first: the kernel and the runner each made a key, the server knew the runner's and the kernel was refused for good; fixed (a key is made only if absent, the kernel dials only once allowed); then quiet while asking, linked within a second of Allow, and the agent answered |
| 2026-12-20 | 27 oldest runner | pass | d52638e5 joined and its agent answered; offered nothing |
| 2026-12-20 | own machine | pass | the server's runner, started again by the server, booted the kernel with no ways and ran the seed |
