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

   The owner's half is F, 1.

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

   The owner's half is F, 2.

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
    header (a script on Linux; on a Mac the file is signed native code since
    2026-12-24: build each from a changed source instead, as in D2): another `id="…"` (so it unpacks apart and says another build),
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

The owner's half, under launchd, is F, 3.

## D. The kernel

The installed program boots a kernel that runs the runner as a bundle
(`docs/loopyard-v2.md`, Kernel). The machine link is `PORT+2` and the
kernel link `PORT+3`; with `--lan` both listen on the network. As in C,
everything runs in the foreground with scratch `HOME` and `XDG_DATA_HOME`,
the shell loop of 16 standing in for launchd.

Before 2026-12-24 a shell could not always stand in for launchd's
`XPC_SERVICE_NAME`: it read `0` inside the program (macOS clears it in a
forked child; Loopyard.app hands it on now), and a runner then says "it is
tried the next time this runner is started" instead of stopping itself. End the runner's VM
(`pkill -f 'beam.smp.*-home <scratch> '`): the loop starts it again,
which is what launchd does after the runner stops itself.

22. **A fresh join runs the kernel.** Join a scratch home with the line
    (4). While it asks, the terminal shows no kernel line beyond "kernel:
    running … from disk" (the seed the program carries) and the kernel
    dials nothing; `machine.pem` holds the key whose ending the terminal
    shows. Allow: within a second "kernel: linked to LAN (direct)", then
    the runner attaches. The page says "Up to date" and
    under it "Kernel xxxxxxxx · software 2.0.0-dev (hash)". An agent there answers.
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

## D2. Layers, and a program under a working agent

A throwaway server as in C, 16 (ports outside 40xx, `--home`, `HOME` and
`XDG_DATA_HOME` under `/tmp`), a scratch machine in the shell loop, and
between them a small proxy with two addresses for the machine link and,
one port above each, two for the kernel link; each can be shut or go
silent. A stand-in agent says one numbered line a second, so a line lost
or doubled shows. Each program below is built from a copy of the tree with
one thing changed, the change only for the scratch machine's `HOME` (the
server's own runner runs the same program, and a program it cannot run is
offered to no one). Start the server again on each.

28a. **The program before to this one, mid-turn.** Join on main's program,
     start a turn of 300 lines, start the server on this one. The runner
     takes it, stops, comes back in about 5 s with the process from its
     keeper; 30 s later it is the program and the one before
     `loopyard.previous`. The record has lines 1 to 300, once each.
28b. **Two broken programs.** One whose boot layer raises as it starts:
     the next start is the old one. One that runs and starts nothing: ended
     after 180 s, then the old one. The agent works through both.
28c. **A program whose kernel never links** (its link layer has no ways):
     its runner is seen, but it is not taken; after 180 s the old one is
     back, and the page says "its kernel did not link to the server".
28d. **A broken link layer**, in a stack for the same program: one raises
     as it is entered (back at once), one has no ways (back after 60 s).
28e. **A format changed.** A runner whose state is version 2 and rewrites a
     file. Alone: changed and good after 30 s. With one that ends the VM
     1.5 s after it starts and has written to the file, and one that ends
     it half-way through rewriting: the next start puts the file back and
     runs the old stack, which reads it.
28f. **Good, then ending.** A stack that ends 1.5 s after each start once
     it was called good: the fourth start runs the one before.
28g. **Keepers both ways.** Start a process under the new program, put
     `loopyard.previous` back by hand: the old runner takes it back.
28h. **Two addresses and the relay**: shut the one in use, silence it, shut
     both with `--relay` at a proxy to the kernel link, open one again; and
     a third address that is a TLS server with another key.

## E. The kernel and ports together

One packed program (`mix package`), the kernel and forwarded ports on
Tether streams in it, on throwaway nodes as in A, C and D: servers with
`--lan`, their own ports and ranges and `/tmp` homes, machines with
scratch `HOME` and `XDG_DATA_HOME`, the loop of 16. The dev server is a
stand-in on the machine's loopback (files with a Content-Length and a
WebSocket echo), registered by a stand-in agent through `open_port`
(`runner mcp`, run from the bundle on disk), opened to anyone, and reached
from the network address over https (`curl -k`, the door's TLS 1.3).

28. **A fresh machine's ports.** As 22; then an agent there registers its
    dev server. At `https://LAN:P1`: a small page; a 200 MB file whose
    SHA-256 is the source's; 100 WebSocket echoes and 1 MB echoed; then 20
    downloads of 200 MB at once, every one whole.
29. **The link cut mid-download.** `kill -9` the machine's VM (its kernel
    and runner) 4 s into a download held to 20 MB/s: curl exits 56
    ("Connection reset by peer") within a second, and the door answers the
    next visitor at once.
30. **Only ports code changed.** Package again with a change in
    `LoopyardRunner.Forward` alone: `mix package` says the same kernel and
    another bundle. Restart the server on it, the machine idle: the kernel
    says "getting …", "trying …", "… was called good", with no program
    taken ("taking it over the link" never appears) and the machine's VM
    the same; its page says Up to date with the new bundle named under it; ports as in 28.
31. **From 5d83e59c, through a broken program.** As 26, with a port
    registered on the old build, and a broken program (15) in the server's
    `downloads/`. Restart the server on this build: the port answers 502
    "<machine> needs its update" and the page "Update ready, waiting for 1
    agent". Update now, end the VM: status 3, "the new program did not
    prove itself; this one runs instead", the page amber "Update failed,
    went back to …" with Try again, and the agent answers. Take the broken
    one out and press Try again: the good one is taken; after the restart
    the kernel runs the seed, "the server acknowledged build …", and the
    port carries a page, 200 MB whole and a WebSocket, on streams.
32. **The server's own machine at a deploy.** A server on the build :4040
    runs, with an agent on its own machine that registered a port. Restart
    it on this build: its log says "local runner … is from an older
    version; replacing it" once, and not again; the new runner boots the
    kernel and runs the seed; the agent answers its next message; its port,
    registered again by that message, carries a page and 200 MB whole.

## E2. The wire

The machine's page Wire section (`docs/loopyard-v2.md`, The wire), on a
throwaway server and a machine joined as in A, with a stand-in agent
serving a port (7) and the byte-copying proxy of 6 and 16 in front of the
machine link.

33. **At rest.** The section says "Healthy, up for …", and once a ping is
    answered ", last round trip … ago"; the machine link "Direct, from LAN"
    (the address Tether sees), "TLS 1.3, TLS_AES_256_GCM_SHA384, Tether
    revision 7" (the session's own: the cipher the runner's Erlang and
    the server agreed; `openssl s_client` from LibreSSL agrees another,
    CHACHA20, for its own session), "None in the last day", messages waiting "None (room
    for 50,000)"; the round trip has a figure within 15 s (Tether's
    heartbeat) and "last answered … ago". No amber or red anywhere. The
    server's own machine: "On this Mac, through its socket file: no TLS".
34. **Bytes move, both ends count.** `curl -sk -o /dev/null https://LAN:P1/big`
    of a 50 MB file: while it runs, the stream is listed (Port N, the
    agent, open for, received, sent); Received on the machine link climbs
    to the file's rate, and the total grows by about 50 MB. Once it ends
    the stream goes, and "carried and closed since Loopyard started" counts it.
    A terminal open on the same machine at once is a row of its own
    ("Terminal", its bytes), as is any stream of a kind the page has
    never heard of (`Tether.streams/1`).
35. **Slow.** The proxy held to a few hundred kB/s with a delay of over a
    second each way: within 30 s the top line turns amber, "Slow: round
    trip 1.4 s", Lately has the period, and the Machines row says "link
    unsteady". Undo the delay: three samples later it is well again.
36. **Stalled.** A visitor that reads nothing (`curl … | sleep 600`): the
    stream says "Waiting at the machine for …" after 5 s, in amber after
    15 s, and within 30 s more the link says "A stream has been waiting …",
    a period of its own in Lately.
36b. **Pings unanswered.** `kill -STOP` the machine's VM for a minute:
    "Not heard from for …" first (nothing at all arrives), and the round
    trip row counts the pings waiting; `kill -CONT` and three samples
    later it is well.
36c. **The program before.** A machine still on the previous program
    (its kernel's Tether has no `streams/1`) attached to this server: its
    page shows its streams and figures from the server's side, with no
    pings from the machine, and nothing in amber for it; it is offered
    this server's program and comes back on it.
37. **Cut.** Kill the proxy and start it again, three times: each is a Down
    in Lately with how long it lasted; Reconnects counts them; after the
    third the link says "Reconnected 3 times in the last hour".

## F. On a real second Mac (the owner, once)

Everything above stands in for launchd with a loop, for a second Mac with
a scratch home on this one, and for the relay with its relayed listener.
What only the owner can do, on his own Macs, in this order:

1. **Start at login.** On a joined Mac installed with the line (not
   foreground): its page says On. Turn it off: the page says Off at once,
   and the runner keeps running (`launchctl print-disabled` lists
   `ai.loopyard2.runner => disabled`). Restart that Mac and log in: the
   machine stays away, and the page says No runner is attached. Start it
   on that Mac with the Add a machine line; it attaches and the page says
   On (installing turns it on again). Then restart once more with it On:
   it comes back after login, by itself if automatic login is on.
2. **The server's own login item.** On :4040's own machine page, Start at
   login says "Started by loopyard-live… it will not come back after this
   Mac restarts". Turn on: it says On, "It starts at the next login; until
   then loopyard-live keeps it running, and its next deploy hands it
   over." `launchctl print gui/$(id -u)/ai.loopyard.local-4040` still says
   "(submitted by"; the plist is there. The next `bin/live deploy` removes
   the submitted job and bootstraps the agent: `bin/live status` says
   "Kept by its login item", `print` shows the plist's path, and the log
   is `~/.loopyard2/server.log`. Restart and log in: :4040 answers without
   anyone starting it, and `bin/live status` and `deploy` keep working.
   Turn it off on the page to undo (it keeps running until the next
   restart; `bin/live` goes back to its own job at its next deploy).
3. **A deploy, under launchd.** C stands in for launchd with a loop;
   launchd's own restart, its throttle and what it does to a job's process
   group are not in it. On a Mac joined with the line (Start at login On):
   deploy a new server build (`bin/live deploy`). Within a minute of it
   attaching the Mac's page says Updating, then nothing, and What it is
   shows the new build. On that Mac: `ls -l ~/.local/bin/` shows
   `loopyard` (0700, new) and `loopyard.previous`; `launchctl print
   gui/$(id -u)/ai.loopyard2.runner` shows one run since, `tail
   ~/.loopyard-runner/runner.log` says "the server acknowledged build …".
   If it falls back, the page says why in amber; on the Mac `cat
   ~/.local/bin/loopyard.refused` has the build, its hash and the reason,
   and `runner.log` the lines around "did not prove itself". To put the
   previous program back by hand: `mv ~/.local/bin/loopyard.previous
   ~/.local/bin/loopyard`, then `launchctl kickstart -k gui/$(id
   -u)/ai.loopyard2.runner`.
4. **The kernel, under launchd.** After 3, on that Mac: `tail
   ~/.loopyard-runner/runner.log` says "kernel: running … from disk",
   "kernel: linked to …" and the runner attached; its page says Up to
   date with "Kernel xxxxxxxx · software …" under it. `launchctl print
   gui/$(id -u)/ai.loopyard2.runner` shows one run since the switch (the
   kernel swaps bundles in place and does not restart).
5. **Ports from that Mac, from a phone.** An agent there serves a page;
   the Ports page's Open in browser on a phone (Safari) shows it; a large
   download and a page with a WebSocket work; switch the Mac's network
   off mid-download: the phone says the download failed, not that it
   finished.
6. **Only ports code changed, under launchd.** The next deploy whose
   runner changed but whose kernel did not: the Mac takes the bundle when
   idle (or on Update now) with no restart of its login item, and 5 still
   works.
7. **The server's own runner at that deploy.** On :4040, the first deploy
   of this build replaces its own runner once (`grep "replacing it"
   ~/.loopyard2/server.log`), every agent there answers its next message
   with its conversation, and its ports work again once registered again.
8. **Through the relay.** A Mac joined through the relay (B, 11): its
   kernel links by ALPN `loopyard.kernel` ("kernel: linked to … (relayed)"),
   takes a bundle as in 6, and its ports work in the app.
9. **Screen sharing, for real.** On the Mac mini (joined through the
   relay), after the deploy that carries Screen: with Screen Sharing on in
   its System Settings, General, Sharing (on the mini, in Terminal,
   `nc -z 127.0.0.1 5900; echo $?` says 0), open the mini's page from the
   Studio (or the phone) and its Screen row: Open. The page asks for the
   mini's own user name and password (Apple's sign-in, security type 30);
   it shows the mini's screen, and a click and typing reach it. Note how
   smooth it is (Apple's server may offer only encodings noVNC draws
   slowly) and whether the Wire's Screen stream waits on credit. If the
   sign-in is refused with the right password, or nothing draws after it,
   that is the one thing no stand-in can show: say exactly what the page
   said. Turn Screen Sharing off on the mini: within a minute its page
   says Off on that Mac.

## G. Terminal

A throwaway server and a scratch-home machine as in A (the packed program,
`MIX_ENV=prod mix package`; a port outside 40xx; `--home` under /tmp).
Sign in as the owner in a browser of its own (`agent-browser --session …
--ignore-https-errors`).

1. **The row.** On the joined machine's page and the server's own, the
   Terminal row says Open with Turn off beside it. A member sees no row,
   and `/machines/<id>/terminal` refuses them.
2. **A shell.** Open it. Type `whoami`, `tty`, `stty size` and `echo $0
   $HOME $PWD`: the person running that runner, a `/dev/ttys…`, the size
   the page shows, `-zsh` (a login shell) and the machine's HOME. Run `top`
   then `q`, and `vi` then `:q`: both draw and leave a clean prompt.
3. **Copy and paste.** Paste a 4,000-character line into `wc -c`: 4000.
   Select output and copy it: the clipboard has it.
4. **Widths.** At 402 by 874 and 1440 by 900, `stty size` follows the
   window, nothing scrolls sideways, and on the phone the key row (esc,
   tab, ctrl, arrows) shows.
5. **The link drops.** Kill the machine's runner: the page says the link to
   the machine dropped, with Reconnect. `ps -ax -o pid,pgid,command` shows
   nothing left of that shell. Start the runner again and Reconnect: a new
   shell.
6. **Ends at once.** With a terminal open in one tab, Turn off in another:
   the first says Terminal is turned off for the machine. Turn it on.
   Signing the device out and removing the machine end it the same way.
   Nine tabs: the ninth is told eight are open.
7. **The machine's say.** Add a machine with Without a terminal checked:
   the command ends `bash -s -- --no-shell`. Join a second scratch machine
   with it. Its row says Set up without it, with no switch; its terminal
   page says how to change it. Started again without the flag, it offers
   one.
8. **The command line.** On the server's own Mac, `loopyard shell <name or
   id> --home <the server's home>` (under `expect`, or by hand in a
   terminal): the remote prompt; `stty size` is the terminal's, and a
   resize is seen; `exit 5` gives status 5 and the terminal is back as it
   was (`stty -a` shows `icanon` and `echo`). An unknown name lists the
   machines and exits 1.
9. **The log.** `grep terminal <home>/server.log`: one line at each open
   and end, with who, which machine, how long and why. None of what was
   typed or shown.
10. **The server restarts under it.** With `top` running in a terminal on
   a joined machine, `server stop` and start it again. The page is not
   reloaded: it says the link to Loopyard dropped, then `top` goes on
   drawing where it was, in the same shell (`echo $$` before and after).
   The server's log says "asked for again … from byte N" and "taken up
   again … from byte N". Reload the page while the server is away or
   just back: the same shell, its last screens drawn again. A reload
   after the shell is gone (more than two minutes) opens a new one.

## H. Screen sharing

As G: a throwaway server and a scratch-home machine, the packed program.
Where this Mac's Screen Sharing is off (do not turn it on for a test, and
never change a system setting), a stand-in takes its port: a script
listening on 127.0.0.1:5900 that speaks RFB as Apple's server does
(`RFB 003.889`, security type 30 only: Diffie-Hellman, then the user name
and password AES-encrypted, checked against a made-up pair), with a
320x240 framebuffer that paints a square where it is clicked and logs
every key. That is the one thing it changes: Apple's own server is checked
on real Macs in F 9.

1. **The row.** On the machine's page the Screen row says Off on that Mac
   while nothing listens (with where the switch is: System Settings,
   General, Sharing), and Open within a minute of something listening,
   without a restart. Ports lists "Screen sharing" for that machine, with
   Open. A member sees neither.
2. **The screen.** Open: the page asks for that machine's user name and
   password in its own form; a wrong one is "did not accept that"; the
   right one draws the framebuffer. A click paints a square there; typed
   letters reach the log as key events. The machine's Wire shows a Screen
   stream while it is open. The password is in no request to the server,
   no LiveView event and no log (the stand-in logs only whether it matched).
3. **Ends at once.** With one open, Turn off on the machine's page: the
   screen page says Screen sharing is turned off, with Reconnect.
4. **Phone width.** At 390 wide the screen fits the width, the Keyboard
   button brings up the keys, and a tap is a click.
5. **The log.** `grep screen <home>/server.log`: one line at each open,
   refusal and end, with who, which machine, how long and why. No bytes.

## I. Update all machines

The pass of `docs/loopyard-v2.md`, "Update all machines", for real: a
throwaway server (`--lan`, its own port and range, `HOME`, `--home` and
`XDG_DATA_HOME` in `/tmp`) and two machines joined as in A 4 with scratch
`HOME` and `XDG_DATA_HOME`. The coding agent is the stand-in
(`test/support/fake_claude`), as versions of Claude Code kept in each
home's `.local/share/loopyard-tools/claude/VERSION/claude` (a two-line
script that sets `FAKE_CLAUDE_VERSION` and runs it), with an account
whose token is not real (as `demo/seed.py` writes one). Which version
every machine runs is the pin in the server's `settings.json`
(`agent_versions.claude.pin`, with `checked` set to now for each piece so
the server looks for no real release); the file is read every time, so
editing it names another.

1. **One by one, and each carries on.** Agents on every machine: one
   mid-turn (`slow …`), one with a sub-agent (`sub …`), one between
   turns, one waiting on a question (`ask …`). Name a newer version: every
   row says "Behind: Claude Code V" and the pass line "3 of 3 machines are
   behind". Update all machines: the pass line counts "Updating NAME, n of
   3 done", the server's own machine first, then as they joined; the row
   at work says "Draining 1 agent". Each working agent's record has the
   interrupt, "Asked the agent for a note of where it is, before the
   update", its answer, "Stopped for an update of its machine. …", a start
   with `resume: true` on the new version in the same session, and "Told
   the agent the update is done, and to carry on". The one with a
   sub-agent is given a minute first. The one waiting keeps its process
   and its request, and answers afterwards.
2. **Written meanwhile.** A message sent to an agent being drained shows
   as "Sent after the update" and is delivered after it carries on (and
   after a server restart, if one falls in between).
3. **The second machine stops it.** On the second machine only, the next
   version is a script that exits 1. Name it, Update all machines: the
   first machines move and their agents carry on; the second is drained,
   its runner says the version does not run, the pass line turns amber
   "Stopped at NAME: Claude Code V is not ready: It is there, but does not
   run. 2 of 3 up to date" and its agent is not left held.
4. **Try again.** Put that version right on the second machine and press
   Try again on its page: its runner asks the version afresh, the pass is
   done within seconds and the agent carries on on it.
5. **A new bundle goes one machine at a time.** Package again with a
   change in runner code and restart the server on it: `mix package`
   names the same kernel and another bundle. About twenty seconds after
   the server started, with no button, the pass line says "Updating NAME,
   n of 3 done": the server's own machine first, then the others as they
   joined, each a few seconds, its agents kept by their keepers and
   answering afterwards in the same session. A machine not linked is
   passed over and takes it when it attaches.
6. **A broken bundle stops at the first machine.** Cut a bundle whose
   entry is a module that is not there (D 24) and start the server with
   `LOOPYARD_BUNDLE=<it>`: the first joined machine takes it and goes
   back ("went back to …: its entry raised UndefinedFunctionError"), the
   pass line turns amber "Stopped at NAME: …; the rest were not touched",
   and the other machines' logs show no fetch at all.

## J. The real coding agents through a restart

The real Claude Code and the real Codex (through codex-acp), with no
account: a stand-in for their APIs on loopback
(`python3 test/support/fake_inference_api.py PORT LOG`), which decides a
turn by the person's words: `use ports` calls Loopyard's `list_ports`,
`use confirm` calls `confirm` (a card on the server's page), `slow N`
says nothing for N seconds, anything else is echoed. A throwaway server
as in I, with `HOME`, `--home` and `XDG_DATA_HOME` under `/tmp`; never
the owner's `~/.claude` or `~/.codex`.

- **Claude Code.** An account whose token is not real (as
  `demo/seed.py` writes one), and in the scratch `HOME`
  `.claude/settings.json` with `{"env": {"ANTHROPIC_BASE_URL":
  "http://127.0.0.1:PORT", "ENABLE_TOOL_SEARCH": "false"}}`: the child's
  environment carries only `HOME` and a few more, so the address goes in
  by its own settings; without the second, Claude Code keeps MCP tools out
  of the request until it has searched for them, which a stand-in does
  not do. The binaries are copies of real versions in the scratch
  `HOME`'s `.local/share/loopyard-tools/claude/VERSION/claude` (a version
  that is not there is fetched from the maker, which needs no account).
- **Codex.** An account of kind `codex` whose key is not real, and
  `openai_base_url = "http://127.0.0.1:PORT/v1"` in
  `<server home>/runner/codex/<account>/config.toml`. This Codex first
  tries a WebSocket and says it fell back; it keeps MCP tools out of the
  request and calls them from JavaScript given to its `exec` tool
  (`tools.mcp__loopyard__confirm(...)`), and asks a model to review each
  such call first, which the stand-in allows in the shape it asks for.

1. **Before.** A message to each agent is echoed; `use ports` answers "No
   ports are open in Loopyard for this agent."; `use confirm` puts the
   card on the agent's page, and Approve gives the agent "Approved: …".
2. **A new runner adopts it.** Kill the machine's runner (a pid this run
   started): the next one logs "took back N processes from their
   keepers". Ninety seconds later the page has no "lost its Loopyard
   tools" line, `use confirm` works as in 1, and the record shows no new
   start and the same session id.
3. **A version move between turns.** Name another version that is there
   (`agent_versions.<kind>.pin`): the record says "Moving from … to …,
   the version every machine runs, between turns", a start with `resume:
   true`, the same session id, and 1 holds again.
4. **A drain, a switch and a pick up.** With the agent in a `slow` turn,
   name a version the machine does not have and press Update all
   machines: "Letting 1 agent finish its turn" with Stop now; pressed,
   the record has the interrupt, the note asked for, "Stopped for an
   update of Claude Code to <version>. The agent left a note first.", a start with
   `resume: true` on the new version in the same session, and "the
   update is done". 1 holds again.
5. **The runner's own code.** I 5 with these agents on the server's own
   machine and on a joined one, one of them mid-turn: afterwards no new
   start in any record, and 1 holds for each.
6. **Whom an update stops.** Two builds that differ in one line of the
   runner, agents on both machines, one with a sub-agent in the
   background (`use agent N`), one in a `slow` turn. Start the server on the other build, and again press
   Update all machines (Machines, Software) before the roll begins:
   "nobody stopped" in the log, the same process ids after.
7. **An update by itself waits.** Name another version with the
   machine's `since` in `updates.json` a day back: "Waiting for a
   sub-agent of api, running for 2 min" on the list, the machine's page
   and Home, nothing drained; once the sub-agent ends, the agent moves
   between its turns.
8. **By hand, with a sub-agent going.** The question names the agent and
   its sub-agent; only that agent gets a new process; its record says
   "Stopped in the background: …", and on the new version it calls
   SendMessage, which answers "Resuming agent …".

## K. A deploy taken as the server runs

A throwaway server as in I, with a second runner joined, and `bin/live`
itself with a scratch `HOME`, `LOOPYARD_LIVE_PORT` outside 40xx and a
`launchctl` first on its `PATH` that only writes down what it is asked.
`bin/live` gives no `--home`, so what it is given is a small script that
passes its arguments to the packed build with one. Needed: a base build A
and variants of it, each packed (`mix package`), whose Machines page shows
which build its page, a function and a `handle_call` come from, and
`:code.all_loaded` modules that still have old code; a terminal running
`top` on each machine; an agent on each that says a numbered line twice a
second.

1. **Hot.** A 3 GB download through a port of the joined machine; six
   seconds in, deploy B (a page, a context, a callback changed): "Taken by
   the running server in … s". The same server pid, the same pid of both
   `top`s, the download's SHA-256 equal, Wire on both machines "Reconnects:
   none", neither runner's log with a new line, the agents' numbers without
   a gap, and all three say B.
2. **Ten in a row**, A and B in turn: processes, memory, atoms and code
   level, no module with old code.
3. **Gone back from.** One whose agents' callback raises, one whose link
   handler raises, one whose `/welcome` raises: exit 1, "Gone back from by
   the server itself: …", 1 holds with the build before.
4. **State.** One with a new state version of a process and a migrate step
   for a file, each with its conversion: "Its migrate step ran", `format`
   one higher, the file changed. `rollback`: the file and `format` as
   before. The same with a page that raises, and with a conversion that
   raises: exit 1, the file byte for byte as before.
5. **A restart.** One with another dependency and another child of the
   supervisor: both named, then the restart as before this.
6. **Not proven.** Start the one of 4 by hand, kill it within ten seconds
   (a pid this run started), start the build before it: the file as it was,
   and "What its migrate step changed is restored" on the page.

Under launchd it is the owner's to run: the next deploy after the one that
brings this is the first the server can be asked.
7. **Another runner layer.** A build that changed the runner's code and no
   more of what a machine runs than that: taken hot; the joined machine's
   kernel link stays up, its machine link drops for a second as the one
   layer is swapped.
8. **A move under way.** An agent with a 3 GB folder moved to the other
   machine; once bytes go, deploy: the same server, the bytes go on, the
   folder arrives whole. With a build that also changed the moves' own code
   and the runner layer: neither machine takes the new layer until the move
   is over; a second deploy on top answers after half a minute that it
   needs a restart, naming `Loopyard.Moves`.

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
| `port_streams_test.exs` | A forwarded port's connections as Tether streams on the machine link (TLS), end to end through the door: 300 MB through one port with the VM's binaries growing by under 64 MB (server and runner share the VM); a visitor that stops reading 200 MB holds up neither a WebSocket on another port nor the agent's messages; a WebSocket upgrade checked once, then 5 MB both ways and closed from either end; a visitor that resets mid-transfer cuts the dev server off and leaves no stream or carrier behind; a machine that goes mid-transfer, while the visitor is not reading, breaks the visitor's connection with a reset (never a close, never a hang); a stream cut mid-answer resets a TLS visitor's TCP beneath its TLS, and a clean end there arrives whole with its close_notify; 128 streams on a link (three ports, each under its 64) and the next visitor told "This port is busy" (503), room again when one goes; the server's handler takes no stream a runner opens; a runner whose Tether speaks revision 5 is let in, its agents run, and its port answers at once "<machine> needs its update" (502). |
| `runner/test/ports_test.exs`, streams | Over the socket file (Tether's `:local`): a stream is taken only for a port the process registered, not another process's by the same number, never for an open naming an address or another shape (`:not_understood`), and dials loopback only; nothing listening is `:closed`; the process ending resets its connections; each direction half closes by itself both ways; a port takes 64 connections, the next is `:busy`. |
| `machine_link_security_test.exs`, ports | The forwarded port in "no clear text" is a real one: a request, its answer and 4 KB both ways carried on a stream of the link, directly and to the relayed listener, none of it readable in the recorded bytes. |
| `moves_cut_test.exs` | A move between two runners, each linked over TLS through a proxy that cuts (`test/support/cut_proxy.ex`): either link dropping while the folder is sent makes it wait, naming the machine, and go on with only what is missing; one that stays away ends the wait with nothing in place, and the same move made again has the same id and sends only the rest; one that drops at the same file each time does not go on for ever; cancelled while it waits, the machine that was away takes everything away when it is back; to another machine instead, what the first try left goes; cancelled while it is written and made again at once, it arrives whole. |
| `runner/test/stream_end_test.exs` | What a stream's end leaves, its handler killed at any moment: an unpack reset with thousands of files written says no first and takes them away in a process of its own, and the same id can be sent again at once; what was being taken away when the runner stopped goes at its next start; a forwarded port's local reader, however slow, gets a reset and not an end when the transfer was cut short. |
| `relay_client_test.exs` | The server's end of the relay hands on at most 32 visitors at once. |
| `ports_test.exs`, "from another address the door speaks TLS" | A forwarded port reached from another address speaks TLS with the server's key first; plain http from there gets no answer. |
| `runner/test/upgrade_test.exs` | A program taken a part at a time is checked against the hash before it is made runnable or run; one part at a time, none over 256 KB; a cut resumes from the last whole part, and a part file for another build is not; a link at the part file or where the new program goes is not written through; a part file another made, or open to others, is started afresh; nothing changes in a folder others can write or through a link at the program; the records are 0600, a link or a large or non-text one is no record, and only known keys are read; promotion keeps the old program; a refusal is remembered by hash. |
| `upgrade_trial_test.exs` | The real launcher, packed as `mix package` packs it, around a stand-in Erlang: a new program that ends at once is gone back from at the next start, once, under five restarts; one never acknowledged is ended at its deadline and gone back from; one killed mid-trial is gone back from, and the old watch leaves the next trial alone; one acknowledged takes the place with the old kept and the watch doing nothing; a switch cut short is finished; only `runner start` tries; a missing program is refused. |
| `machine_upgrade_test.exs` | Over the real link: a machine on another build takes the server's, stages it and stops to switch when idle; on the server's build nothing is offered; with a process running it waits and says how many, switching when it ends, or at once on Update now; a refused build is said and not taken until Try again; another build than the one refused is taken; a build on trial is acknowledged and becomes the program; a 24 MB transfer cut on the wire resumes and arrives whole; a runner with no build in its hello is sent nothing new; the offer is by size and hash; a runner on trial is told it is good. |
| `machine_link_security_test.exs`, "a machine's program" | Parts go only to a machine let in by its key on the link (direct or relayed), never to a run turned away or the local runner, and only of a build held here; a runner with another server's pin takes nothing; bytes that do not match the link's hash are not kept, not run, and refused; what is staged is 0700/0600 and a link at the staging paths is not written through. |
| `machine_update_page_test.exs` | The build in What it is; behind on this server's build with the one Update (which says what happens to its agents), calm while taking or switching, Updating rather than Offline while it is away switching, failure in amber with Try again, ready for a start by hand, and nothing to press for a member. |
| `pass_test.exs` | The pass alone: one machine at a time in order through its three steps, a machine up to date not touched, a failure stops it after its agents are picked up, passed over and catching up on attach (also after it is done), passed over for an answer or a turn, machines removed, and read back from disk at every step. |
| `agent_pause_test.exs` | With the real runner link and the stand-in for Claude: a turn that finishes by itself in its time is never interrupted and no turn starts meanwhile; Stop now skips the wait; the time running out interrupts; given up on while its turn is let finish, it goes on; a working agent leaves a note, stops and carries on in the same session; what is written meanwhile is delivered after, in order; a sub-agent's while; a background command named after; an approval left as it is with the same request; one that will not settle stopped as it is; between turns; no process; never mid-turn in quiet mode; picked up before it settled; held across its server starting again. |
| `updates_test.exs` | The pass as `Loopyard.Updates` runs it over stand-in machines: order, each step waited for, three machines with the second failing, a machine that does not come back, not linked and catching up, one machine by hand, passed over for an answer, by itself only after the set time and never mid-turn, and started again mid-pass. |
| `updates_machine_test.exs` | The real steps on the test machine: behind on a named Claude Code, an agent mid-turn drained and picked up on the new version in the same session, one waiting on an approval left with the same request, a version that does not run stops the pass, an agent that will not settle. |
| `machines_update_page_test.exs`, `update_line_test.exs` | Each machine's line and the pass's line, as words and on the page: behind and up to date, Update all machines over three stand-in machines with the second going back, a machine with a working agent through draining, switching and up to date, a member cannot press, and the agent's page while held. |
| `runner/test/fetch_test.exs` | Held to a key, the runner sends nothing over plain http (a fake listener receives zero bytes), for a fetch, a download and a join. |
| `pages_test.exs` | A member cannot make a command, re-key or remove a machine, nor allow or turn away one asking (and sees it waiting for an owner); Add a machine shows its command as it opens, the same one on reload, in two tabs and for a reconnect, at Allow when reopened while its Mac asks, a new one once answered, and replaces one that ran out by itself; the request is one line of facts and one quiet key line, no tiles, and Allow moves it on to joined with Start an agent, which opens the form on that machine at `~/` with its box taken and the one line that the project must already be there; a machine asking is the column's row over a phone's Home and places; one name on Home, the column and Add a machine; a removed machine is said at the top of the list; a hostile Host is only ever text in the join script; the script cut short runs nothing. |
| `machine_link_security_test.exs`, "a machine is allowed by hand" | An unallowed key is refused at the link, is no machine and learns only that it waits (and only with both its code and its key); Allow lets in the key that asked and no other; a second key with the same code is turned away; Not mine is heard and keeps nothing; a request runs out after an hour; a member cannot allow or refuse; at most ten ask at once; the wait is held, not hot, and ends at once on an answer; a line to set a machine up again asks too. The join over https through the recording proxy: asking, waiting and the Allow cross with nothing readable. |
| `kernel_link_security_test.exs`, "no clear text on the wire" | The kernel as `LoopyardKernel` starts it (`Keel.Stack` and `Keel.Link`, a folder of its own) dials the kernel link through the recording proxy, directly and to the relayed listener, and fetches a bundle named with a marker: the marker is not in the recorded bytes, no 32-byte run of the bundle is, every connection offers TLS 1.3 alone, and nothing of the machine's private key is in the log. The bundle carries an application the server's VM has, and is declined. |
| same file, "doors that stay shut" | On the kernel link a TLS 1.2 client is refused, a client with no certificate is refused, plain bytes get no answer in kind, one address holds at most 16 connections, and a server with the wrong key is shown no client certificate and no application bytes by the real kernel. |
| `kernel_link_test.exs` | A kernel is offered the server's bundle and its parts reassemble to the offered hash; `:keep` when it runs that bundle or the server has none; hellos, parts and steps out of the contract's bounds are not understood or dropped; steps reach `Loopyard.Kernels`; a bundle on trial is told good only once the runner says it runs it; a retry is offered once, when asked; a kernel gone shows as away; an unknown key is refused; through the relay it is served alike, and not at all while remote access is unpaid. |
| `kernel_not_known_test.exs` | The real kernel through the recording proxy: a removed machine's key (removed while away, or removed while attached and started again with the key put back) is said once in the runner's words and not dialed again for the five minutes (none in 8 s; one when the wait is over, refused again, nothing more said); a known kernel is linked again within 7 s of the kernel link's listener being killed and started again. `keel/mothership/test/link_test.exs` holds the same generically, and that an unreachable mothership is never taken for one that does not know the node. |
| `keel/mothership/test/stack_test.exs`, `link_layer_test.exs`, `ways_test.exs` | Only the layers that differ are fetched and swapped; a layer that crashes, hangs or dies on trial, and a link layer that crashes, hangs or never links (in a VM of its own, its mothership out of its reach), are gone back from; good counts only after the wait, and a good stack that ends start after start is gone back from; a format changed is kept, undone, and undone after a migration that fails, raises, or is cut short; what is kept on disk; two addresses and a relay with one shut, silent, and back. |
| `macos_program_test.exs` | The Mac's native program around a stand-in for the runtime: signed whole, one identifier and the same Loopyard.app in two builds, a changed byte seen; Loopyard in the process list with the runtime under it; arguments, input, output, status and signals pass through; launchd's name reaches the runtime; killed, it leaves no runtime behind. |
| `programs_test.exs` (runner) | Which unpacked programs go once one was called good, and that one still running, installed, before it or next never does. |
| `bundle_test.exs` | Cut twice from one build, the same bytes; the manifest names the runner and its libraries less the kernel's, the entry, the wire version and the kernel build the beams on disk make (equal to the loaded kernel's); protocols consolidated; served parts are the bundle. |
| `kernel_pages_test.exs` | Each state in one line on a machine's page and in the list, amber only for went back and did not take; waiting with Update, went back with Try again; live as it changes, "Waiting to hear from" when gone; the server's own bundle named; Up to date without a kernel. |
| `keel/test` (`cd keel && mix test`) | Generic, with an example mothership and bundle: the contract's guards; the store (atomic installs, modes, links, a hostile manifest, a bundle too large refused before unpacking, a leftover trial rolled back, refusals kept, a file made only if absent); the transfer (hash mismatch, cut and resumed, links); the loader (the consolidation traps, no application, module or non-protocol the kernel has, the code path confined); the node (first boot, waiting for idle and Update now, a crash goes back and is not fetched again until a retry, the health gate, a bundle for another kernel not offered, runs from disk with no mothership, the seed, dialing only once the host gives a way); the mothership (keep, run, refused, parts in range, a progress flood thinned); one-shot commands from disk; no options in a dial's error. |
| `kernel/test` (`cd kernel && mix test`) | Loopyard's layer: what it reads of the runner's command line and folder (a link or a large file is not read), the ways (the kernel link beside the machine link, the relay by ALPN), none for the server's own runner, none before the machine is one and no key made, two making the key at once hold one. |
| `local_runner_streams_test.exs` | The server's own runner left over from a build whose Tether speaks only revision 5 is replaced as it attaches, once (`LocalRunner.outdated/1` called one time), and the one that speaks revision 6 is kept; the socket file's, the machine link's and the relayed listeners all take 128 streams and hold 2 MB of each; a stream the server opens on the socket file reaches the runner's `handle_stream/2` (refused there only as no such port is open), and one of another shape is `:not_understood`. |
| `bundle_test.exs`, ports and the allow rule | `Forward`, `Ports` and `Link.Handler` (with `handle_stream/2`) are in the bundle and none of the kernel's modules is the runner's; the runner with `Forward` alone recompiled cuts a bundle with another hash, one changed file, and the same kernel build. A bundle carrying a module of `LoopyardKernel`, `Loopyard.Pin`, Keel, Tether, `:ssl`, `:lists` or `Kernel`, or the application of any of `loopyard_kernel`, `keel`, `tether`, `ssl`, `crypto`, is refused before anything loads. |
| `machine_upgrade_test.exs`, a kernel before streams | A runner whose kernel has another build and whose link speaks revision 5 is offered the server's program, by size and hash, and cannot carry streams; one on this server's kernel is never offered the program. |
| `kernel_pages_test.exs`, ports | A runner without streams that is offered nothing (from before builds over the link) says on its page and in the list that its agents' ports cannot open, and to run the command under Set up again. |
| `keel/test`, `kernel/test`, the own machine and the join | With `seed_first:` a kernel that dials nothing runs the bundle shipped with it before an older good one (without it, the good one); the server's own runner (`--socket`) is started that way, a machine is not. The join line's dashed `--name=`/`--join=` read as values; started with `--join` the kernel dials only once the runner has kept the server's name (allowed). |
| `runner/test/shell_test.exs` | The helper is built with the runner and carried in its priv, and a bundle's copy without its executable bit runs from a private 0700 copy; a shell stream is a login shell on a tty, as this user in HOME; a resize changes `stty size`; the stream ending hangs up the shell and everything it started (a `nohup` child too); the shell's exit status ends the stream after all it wrote; `--no-shell` refuses whatever the server asks, and is kept with the start's flags; a system without a shell, Windows and unknown systems say unsupported; an unknown service and a bad size are refused. |
| `runner/test/screen_test.exs` | The screen is a named machine port (macOS's profile: `"screen" => {:port, 5900}`): its stream reaches that port on loopback (a stand-in that says `RFB 003.889` and echoes) and carries 200 KB of every byte value both ways, tracked on the Wire as kind `screen` with nothing else said; the server naming a port, a host or anything else is refused and nothing connects; `off` when nothing listens and `available` once something does, without a restart; the vitals report carries what it offers; `--no-screen` refuses whatever the server asks; a system with no way (Linux, Windows) refuses it. |
| `screens_test.exs` | Owners only: a member, an unknown machine, a signed-out device, the switch off (its own, not Terminal's), a machine set up with `--no-screen` or reporting none are refused; Turn off, signing out and removing the machine end an open screen; the viewer going ends it at once; four at most; each open, refusal and end logged with who and where, never a byte; Screen Sharing off at the Mac is refused with where to turn it on, and turning it on works at the next open; a change in the machine's report reaches its facts; nothing that passes crosses the machine link in the clear (recording proxy). |
| `screen_socket_test.exs`, `screen_page_test.exs` | A real WebSocket to the test server: an owner's page cookie and CSRF token open the screen, RFB and 150 KB both ways intact, the screen ending with the socket; no session, a wrong or missing token or no machine is a 403 before the upgrade; a member is refused with words; the switch and signing out end it with words; a text frame from the viewer is dropped and the session receives only the binary bytes (traced). The Screen row in each state, the screen page for an owner (the hook, its own script, a login form with no LiveView binding and no field names, noVNC only in `screen.js`), refusing a member and saying why it cannot open, and the Ports page's "Screen sharing" row for owners only. |
| `machine_link_security_test.exs`, key material; `no_clear_text_test.exs`, web | The machine's private key (its DER and the scalar inside it, as is and as base64) is in none of the bytes of the machine link, directly or relayed. The guard against older TLS reads `lib`, `runner/lib`, `kernel/lib`, `keel/lib`, `packages` and `rel`. The web listener's TLS is 1.3 alone (`Plug.SSL`'s strong suite), as the machine link's, the kernel link's and a forwarded port's are. |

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
| 2026-12-20 | ports, a transfer that breaks | pass | in the test VM (real door, `Forward`, runner and TLS machine link): curl 8.14 (LibreSSL) on a 100 MB download, the link stopped mid-way: 56 "Connection reset by peer" with a Content-Length and close-delimited alike, plain and TLS (TLS by the door alone, its far end cut as `Forward` cuts it); whole: 0. Before, a close-delimited one cut short gave 0 and a TLS end with no close_notify gives 0 on LibreSSL curl (56 on OpenSSL curl), so only a reset reads as broken everywhere. An immediate reset to a reader whose window is shut was lost 3 of 8 times on loopback, never once the bytes sent were taken first. |
| 2026-12-20 | stream window on a slow link | measured | one 64 MB download through a forwarded port, the machine link through an Erlang proxy holding each byte 20 ms (then 50 ms) each way: 1 MB 5.2 to 5.6 MB/s (2.3 to 2.4), 2 MB 8.6 to 10.7 (3.8 to 4.1), 4 MB 16.5 to 17.8 (7.8 to 8.0); binaries grew by under 12 MB, one reader keeping up. The proxy alone moves a 1 MB stop-and-wait in about 124 ms at 20 ms each way (not 40), and the Mac's load was over 100, so the figures compare windows, not links. The server's window is now 2 MB. |
| 2026-12-20 | ports on streams | pass | throwaway server (`--lan`, its own ports range) on the streams build, docs stand-in agents on its own machine (socket file) and on a joined scratch machine (TLS); a dev server stand-in on 8000 with files and a WebSocket echo; open to anyone, through the door over https. Small page 200 in 7 ms; 200 MB in 0.9 to 1.1 s (180 to 228 MB/s) both ways in, identical bytes; WebSocket 101, 100 echoes median 0.2 to 0.4 ms, 1 MB echoed in 86 to 102 ms; 20 downloads of 200 MB at once all whole in 10 s (direct) and 21 s (socket file); peak RSS during them 198 MB server, 149 MB runner. Through a proxy holding each byte 20 ms each way: 11.9 MB/s per download, 87 MB/s for 8 at once. |
| 2026-12-20 | ports, the tunnel before | for comparison | the build before (main, `tcp_data`) on the same Mac: 228 MB/s on loopback, but 7 of 9 downloads by the socket file ended short (64 to 448 KB missing); 20 at once stalled (one ended, short; 19 still waiting after 17 minutes); through the 20 ms proxy 11.4 to 12.1 MB/s, the same as streams. |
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
| 2026-12-20 | 22 fresh join, the kernel and streams together | fail, fixed, pass | the kernel dialled once while the runner asked (it made the key, then asked over https before writing `asking.json`): "refused this side's hello"; fixed (with `--join` the kernel waits for the server's name, kept once allowed); then nothing dialled while asking, Allow at 19:29:46, "kernel: linked" at :47.6, the runner attached at :48.8 |
| 2026-12-20 | 28 fresh machine's ports | pass | program 24,518,004 bytes, bundle 430,446 (95b1207f) for kernel 6aaefe1e; small page 200 in 9 to 63 ms over TLS 1.3; 200 MB in 2.2 s (95 MB/s), SHA-256 equal; 100 WebSocket echoes, median 1.9 ms, 1 MB echoed in 387 ms; 20 downloads of 200 MB at once all whole and equal in 24 s (load 60 to 500) (`/tmp/int-terminal-1-*.txt`) |
| 2026-12-20 | 29 link cut mid-download | pass | 95 MB of 200 in, the machine's VM killed: curl 56, 0.27 s after the kill; the next visitor was answered at once (the port went with its process) (`/tmp/int-terminal-2-cut.txt`) |
| 2026-12-20 | 30 only ports code | pass | `Forward` alone changed: bundle a283f2e5 (430,502 bytes) for the same kernel 6aaefe1e; the server restarted on it, the idle machine linked at 19:34:51, fetched it, tried it at 19:35:05 and called it good a second later, in the same VM, with no program; page 200, 200 MB equal, 50 echoes (`/tmp/int-terminal-3-bundle.txt`) |
| 2026-12-20 | 31 from 5d83e59c through a broken program | pass | server restarted on this build at 19:37:24; the old runner attached 14 s later and took the broken program; its port 502 "needs its update" in 10 ms; Update now and a restart: status 3, "did not prove itself", amber "Update failed, went back to 2.0.0-dev-241f1eb889a0", the agent answered; Try again took the good one in 15 s; after the restart the kernel ran the seed and the build was acknowledged at 19:43:38; 200 MB in 1.0 s equal, 50 echoes (`/tmp/int-terminal-4-*.txt`) |
| 2026-12-20 | 32 own machine at a deploy | pass | a server on 6df2450d (the build :4040 runs) restarted on this build: "local runner … is from an older version; replacing it" once at 19:45:41, the new runner on the kernel at :44, attached at :45; none more in three minutes; the agent answered its next message; its port carried 200 MB equal in 1.0 s and 20 echoes (`/tmp/int-terminal-5-*.txt`) |
| 2026-12-21 | G 1 to 5 terminal | pass | packed program, throwaway server on 5310, scratch machine over the TLS link: `bradgessler`, `/dev/ttys005`, `56 182`, `-zsh`; top and vi clean; 4000 pasted, 4000 counted; phone `51 49`, desktop `56 181`, no sideways scroll; runner killed: "The link to … dropped." with Reconnect, no process left; Reconnect gave a new shell; beam killed with `sleep 7777 &` running: both gone. Keystroke to echo, 20 keys: own machine median 173 ms (max 258), scratch machine 118 ms (205), with the Mac's load 120 to 370 |
| 2026-12-21 | G 6, 7 | pass | Turn off in a second tab ended the first ("Terminal is turned off for …", log "ended after 12s: off"); a machine joined with Without a terminal said Set up without it, no switch, and its page said how to change it |
| 2026-12-21 | G 8 command line | pass | own machine and the scratch one: prompt, `30 100` in 15 to 17 ms, resize to `45 120` seen, `exit 5` gave 5, `icanon` and `echo` after; unknown name listed both machines, exit 1; a new bundle (ea2943e1) for the same kernel was taken by the scratch machine with no program |
| 2026-12-21 | G 9 log | pass | "terminal … opened on … by this Mac's command line" and "… ended after 1s: the shell exited (5)"; no bytes |
| 2026-12-23 | I 1 update all, one by one | pass | packed program, throwaway server on 5710, its own machine and two scratch machines, five stand-in agents on Claude Code 1.0.0; 1.1.0 named, Update all machines: own machine and the first scratch one each drained, proven and picked up within 3 s, the third after the minute its sub-agent was given; every working agent left its note, started again with `resume: true` on 1.1.0 in the same session and was told to carry on; the agent waiting on a question kept its process and request and answered after four passes, three bundle changes and four server restarts |
| 2026-12-23 | I 2 written meanwhile | pass | "Sent after the update" on the agent's page while it drained; delivered when it carried on |
| 2026-12-23 | I 3 the second machine stops it | fail, fixed, pass | 1.2.0 exits 1 on the last machine only: the first two moved and carried on, the pass stopped there with "2 of 3 up to date". Found: the process started for the pick up ended at once and its agent stayed "Updating" for the five minutes the pick up may take (fixed: `Pause.ended/1` at `:starting`); the proof could be read from what the runner said of the version before (fixed: a version there and not yet spoken for is waited on); the line said "Went back:" of a version that had gone nowhere |
| 2026-12-23 | I 4 try again | fail, fixed, pass | a version that did not run was asked again only after ten minutes (fixed: asked afresh when the server names its versions again, and Try again waits for that answer); then: version put right, Try again, done in 3 s, the agent on 1.2.0 in the same session |
| 2026-12-23 | I 5 a new bundle meanwhile | pass | four builds, kernel 4fcf296b each time, bundles ddd7c8bf, 8b98d8b1 (twice: a server-only change cut the same bundle) and b9a01d6c (the runner change of I 4); both scratch machines got, tried and called each good as they attached with agents mid-turn, which went on |
| 2026-12-23 | J 1 to 5, Claude Code | pass | real Claude Code 2.1.346, 2.1.357 and 2.1.340 against the stand-in API, a throwaway server on 6810: `list_ports` and `confirm` (card, Approve, "Approved: Fake deploy") before and after a killed runner (three times), a move 2.1.346 to 2.1.357 between turns, a drain mid-turn with Stop now onto 2.1.340 (fetched from the maker), and two rolls of new runner code, on the server's own machine and on a joined kernel machine with a turn running; one session id each throughout, no "lost its tools" line |
| 2026-12-23 | J 1 to 5, Codex | pass, one found and fixed | real codex-acp 2.16.1 and 2.17.0 (Codex 0.179.0): the same through a killed runner, a move 2.16.1 to 2.17.0 between turns and both rolls, one session id. The drain mid-turn ran (interrupt, note, stop, pick up with `resume: true`), but the switch stopped the pass with "Codex 2.16.1 is not ready: npm notice is not a version": npm's own notice after the version was read as the version (fixed, `Tools.Codex.npm_version/2`) |
| 2026-12-23 | I 5 one machine at a time | pass | three builds in turn: about 20 s after the server started the pass went the server's own machine, the first joined, the second, each attached on the new build before the next was offered it (logs: the second's "getting" follows the first's "attached"); 72 s and 49 s for three machines on a Mac at load 190, where the packed `runner mcp` check took 8 s instead of 0.3 |
| 2026-12-23 | I 6 a broken bundle | pass | entry `LoopyardRunner.NotThereAtAll`: the first joined machine got it and "went back to 069379d0a663: its entry raised UndefinedFunctionError" 0.6 s later, attached again in 1.1 s; the second machine's log has no "getting" at all; the page: "Stopped at …: It went back from 2.0.0-dev: its entry raised UndefinedFunctionError. 1 of 3 up to date; the rest were not touched", that machine "Went back to 069379d0", the other "Behind: software 2.0.0-dev" |
| 2026-12-23 | G 10 the server restarts under a terminal | fail, fixed, pass | `top` in a terminal on a joined machine, the server stopped and started: found that the page took the shell up but drew nothing, because its socket had fallen back to long-poll while the server was away and long-poll carries no binary frame to a page (fixed: `ob`, base64), and that the page lost its terminal when it came back before the machine had linked (fixed: not linked is no longer a page without a terminal). Then: taken up from byte 29644 four seconds after the start, `top`'s clock running, shell pid 9442 before and after, and again through that machine's bundle switch |
| 2026-12-23 | G 10 reloaded meanwhile | pass | the page reloaded 14 s after the server came back: "asked for again … from byte 0", the screen drawn again from the keeper's history, `top` (pid 20777 under the same shell) running on; a tab whose shell had ended opened a new one without a word |
| 2026-12-23 | I 6, put right | found, fixed | started again on the good build: all three "up to date", but the machine that had gone back still said "Went back to 2.0.0-dev (069379d0)" in amber, of the software that was by then the right one (fixed in `SoftwareLine`: gone back to what the server offers now is at rest; by a test, not run again for real) |
| 2026-12-23 | `server stop --agents` | found, fixed | it said "Loopyard and this machine's agents have stopped" while the three real agents ran on under their keepers (fixed: `LocalRunner.end_kept/1`; run against that same folder it ended the 3 keepers and all 11 processes under them) |
| 2026-12-24 | J 6 whom an update stops | fail, fixed, pass | real Claude Code 2.1.346 and 2.1.357 and Codex 2.16.1, a throwaway server on 6950, its own machine (3 agents) and one with a kernel (2): four rolls and two presses with new runner code, all with the same process ids. The first press never finished on the machine with a kernel: it was told to switch to a bundle it had not been offered (fixed, `KernelLink.now/1`; the next took 1 s). With both the bundle and a version waiting there, only the agent on the old version stopped |
| 2026-12-24 | J 7 an update by itself waits | pass | behind for 25 hours: waited on api's sub-agent and on site's turn; released, api moved from 2.1.346 to 2.1.357 between turns within the minute |
| 2026-12-24 | J 8 by hand, with a sub-agent going | pass | named in the question; docs and web kept their processes; api left its note after 61 s, and on 2.1.357 its sub-agent was resumed in the same session |
| 2026-12-24 | 28a program, mid-turn | pass | main at 301cd95b to this build: down 5.3 s (3 s of it the loop's), "took back 1 processes", 300 of 300 lines in order from one process; `codesign --verify --deep --strict` passes on the file as the machine wrote it and on Loopyard.app |
| 2026-12-24 | 28a first try | fail, fixed, pass | the server was killed by macOS at its first coloured code (an entitlement); a runner behind Loopyard.app did not know launchd keeps it; 29 of 330 lines were lost in two of ten reconnects (a line said as the link came back was taken before the ones held; older than this work) |
| 2026-12-24 | 28b broken programs | pass | raises: back 7 s after the switch; starts nothing: ended at 180 s and back; the agent's 200 lines all there |
| 2026-12-24 | 28c kernel never links | fail, fixed, pass | first taken for good, as only its runner was asked; now back after 183 s, and the page says why |
| 2026-12-24 | 28d broken link layer | pass | raises: back in 0.2 s; no ways: back after 60 s; both by themselves, linked again under 0.5 s later |
| 2026-12-24 | 28e a format changed | fail, fixed, pass | the one that ended 1.5 s after its start had been called good in 0.1 s, and ended for ever; now good counts after 30 s; then all three as written |
| 2026-12-24 | 28f good, then ending | pass | "went back … it ended 3 times in a row soon after it started" at the fourth start |
| 2026-12-24 | 28g keepers both ways | pass | a process of the new program's taken back by main's, then by the new one again: 121 of 121 lines |
| 2026-12-24 | 28h ways | pass | the times in `docs/loopyard-v2.md`, The link; the server with another key read nothing |
| 2026-12-24 | K 1 hot | fail, fixed, pass | packed builds, a throwaway server on 47500, load 150 to 350: 3,000,000,000 bytes equal at 63 MB/s across it, taken in 10.7 s, 124 lines of each agent with none missing (longest wait 553 ms), no link made again. Found on the way: lines let go of when a runner links again (`Agents.Server`; the fix kept after the merge with 28 is the one there, `ahead/3`), and the server's own runner started again after every deploy (`LocalRunner.outdated?/1`, and a bundle whose hash changed with the order of atoms, `Keel.Bundle`) |
| 2026-12-24 | K 2 ten in a row | pass | 10.5 to 10.9 s each; processes 1,224 to 1,229, memory 132 to 142 MB, code 27,333 to 27,336 kB, atoms 31,978 throughout, no old code; 275 lines each, none missing, longest wait 512 ms |
| 2026-12-24 | K 3 gone back from | pass | "Loopyard.Agents.Server.handle_info/2: broken on purpose", "Loopyard.RunnerLink.handle_cast/2: link broken on purpose", "/welcome answers 500"; no line missing, longest wait 2.0 s over seven deploys |
| 2026-12-24 | K 4 state | fail, fixed, pass | format 3 to 4 and back; found: `rollback` did not wait for a server that took 28 s to stop, so its migrate step was not undone and nothing came up (fixed in `bin/live`), and the page called an undone update "updated and restarted" (fixed, `Deploy.Record`) |
| 2026-12-24 | K 5 a restart | pass | "jason changed; the server now also runs :hot_proof; Loopyard.Application changed, which is not replaced as it runs"; up in 17.8 s |
| 2026-12-24 | K 6 not proven | pass | killed with the snapshot on trial; the build before restored `updates.json` and format 3 as it started |
| 2026-12-24 | K 1 to 6 again, with moves, fewer drains and layers merged | fail, fixed, pass | load 90 to 480: 11.1 s under the 3 GB download, both links of the joined machine up throughout; ten in a row 10.5 to 26 s, 1,227 to 1,229 processes, 134 to 138 MB, atoms 32,553 throughout; five broken builds gone back from. Found: a terminal whose page had just gone held the old code for up to 30 s, so going back ended in "not well" and a restart (fixed, `Loop.hand/2`) |
| 2026-12-24 | K 7 another runner layer | pass | taken in 11.7 s; the joined machine's kernel link up 10 min across it, its machine link down 1.2 s, the layer good 30 s later; no line missing |
| 2026-12-24 | K 8 a move under way | fail, fixed, pass | 3.0 GB in 7 files, taken at 53 MB and again while the agent finished up: arrived in 73 s, equal bytes. With the moves and the runner changed: at first the server's own runner restarted for the new layer in mid-send and the move was put back (fixed, `Updates.Machine`, `Pack.under_way/0`), and a second deploy could not ask at all (fixed, `Deploy`); then arrived in 62 s, both machines switched 2 s after it |
