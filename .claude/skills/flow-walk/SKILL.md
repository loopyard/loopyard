---
name: flow-walk
description: How to build and prove a getting-in flow in Loopyard — setup, sign-in, pairing, invites, connecting an account, joining a machine, anything a person walks through once and that touches security. Load this BEFORE changing lib/loopyard_web/controllers/join_*, live/welcome_live.ex, the setup steps in accounts_live/agents_live, people_live pairing, or lib/loopyard/sign_in.ex, and before telling the user a flow is ready to try. Pair with ui-build and ui-rhythm.
---

# Walking a flow

Every rule here came from the owner getting stuck on a screen during the
remote-access walkthroughs (December 2026). The standard he set: security
that works is step by step. It should feel formal and important, flow
without a stall, and never need thinking about again once you are through.

## What every screen of a flow owes the person

1. **Where they are.** Draw the steps (`LoopyardWeb.JoinHTML.steps/1`) with
   the current one named. A screen that is one of the first owner's setup
   steps uses `setup_steps/1`.
2. **The state they are actually in, in the heading.** "You're securely
   connected" belongs only on the page right after the certificate warning.
   A device that reached the server but is not signed in is "This device
   needs approval", not "connected".
3. **One thing to do**, on one primary button named for what it does
   ("Sign in with Claude", "Continue as Brad"), never "OK" or "Next".
4. **What comes next, before they leave.** If a step sends them to someone
   else's site (Claude's sign-in, a browser warning), say up front what they
   will see there, what they bring back, and where it goes. The place it
   goes (the code box) is on the screen before they leave, not after.
5. **The thing they reached, shown as a thing.** `JoinHTML.server_card/1`:
   name, address, encrypted or not, the end of the key.
6. **Nothing the system can decide.** Do not ask for a name for an account,
   a label, a choice with an obvious default. Decide it and let them rename.
7. **One field per kind of input.** Never two boxes that take the same
   secret (the owner was explicit: one box takes the Claude code or a token).
8. **No dead screen.** Every wait says what it is waiting for and ends by
   itself with a reason; every refusal tells the device that was refused.

A code or QR shown to be approved by someone else is an identifier, not a
secret. Say so on the screen, show the same digits on the approver's screen
to be matched, and show what is asking (device, address) before Allow.

## Sizes

A flow page is built for a phone first and must be a page, not a phone's
column, on a desktop.

- Stand-alone pages (join, welcome) sit in `JoinHTML.stage_class/1`, which
  centres the column and draws it larger on wide screens. Use it; do not
  hand-roll `max-w-sm mx-auto`.
- Setup steps inside the app shell pass `centered` to `<.shell>`.
- Two things side by side (what you reached, what to show someone) become
  two columns from `md:`; one column below it.
- Check 390, 1440 and 2560 wide. The owner's own window is often about 900
  wide on a large display, so check that the `md:` layout is right there too.

## Dead ends to walk, every time

For each flow, open each of these in a real browser and read the screen as
someone who has never seen it:

- no link at all on a new server; no link on a set-up server
- a link that never existed; a link already used; a link too old
- the form sent empty; a name already taken
- a wrong code typed; a scanned code that is no longer waiting
- the approver says no; the approver removes the device or the person later
- the person signs themselves out
- the outside step fails: code copied short, code from an earlier try,
  the outside program not installed or not answering
- the page reloaded in the middle; the server restarted in the middle
- wandering off to Home mid-setup and finding the way back

Each must say what happened, why it probably happened, and the one way on.

## How to prove it before saying "try it"

Tests passing is not this. Do all of it:

1. Start a throwaway server, never the owner's: a packed binary copied to
   `/tmp`, `server start --lan --home /tmp/ly-qa --port 4061`. Use its
   `https://<lan address>` so the encrypted path is the one walked.
2. Drive it with `agent-browser --session <who> --ignore-https-errors`, one
   session per device (owner, second device, invited person).
3. Screenshot every step and dead end at the three widths and look at each.
   A side-by-side of desktop and phone (ImageMagick `+append`) reads well.
4. For a step that runs an outside program (`claude setup-token`), run the
   real program in a pty and see what it prints for good, short and wrong
   input. Do not guess its words or its keys.
5. Stop the server, close the browsers, and say plainly what was walked and
   what could not be (a real phone, a real camera, a real Claude login).

## Things learned the hard way

- `claude setup-token` is a full-screen program. A long code written with
  its Enter in one write is read as a paste and the Enter never registers:
  it hangs. Write the code, then send `\r` on its own about 700 ms later.
- It answers a short code at once ("doesn't look like the full code… the #
  in the middle") and goes on waiting; go back to waiting with that reason
  instead of failing the sign-in.
- A long-lived Claude token cannot read whose it is (the profile endpoint
  answers 403), so an account cannot be named by its email automatically.
- Safari on iPhone is strict about a server certificate even when the
  person accepts it: it needs the names and addresses it is for, to be
  marked for server use, and to last about a year (`Loopyard.ServerKey`).
  Making a new certificate makes every browser warn once more; the key and
  its pin do not change.
- A page opened inside another app's browser cannot show the certificate
  warning's way through. The guide link (`Loopyard.Connect.guide/1`) exists
  for that; give it, not the bare address, to anyone on another device.
- Restarting the server ends a Claude sign-in that is under way. Say so
  when you restart an instance the owner is in the middle of using.
- No JavaScript on content pages and nothing read from `#`; state goes in
  the path or the query. He prefers RESTful paths (`/people/allow/:digits`).
- A phone's blank page after the certificate warning was not the
  certificate: Safari's first request after the warning carries an HTTP/2
  header with no value, and Bandit 1.12.5 raised on it. The network
  listener is HTTP/1.1 only for that reason (`Loopyard.Application.listeners/2`);
  do not turn HTTP/2 back on without proving that request on a real phone.
- When a browser does something unexplained, start the server with
  `LOOPYARD_TRACE=1` and read what it actually asked for before guessing.
  Many "Certificate Unknown" lines in a row, spaced like a backoff, are an
  old tab's socket retrying against a new certificate, not the page load.
- A scratch runner from a join command is the packed program's unpacked
  `beam` under that scratch home, not `loopyard`: stop it by the home's
  path (`ps aux | grep <scratch home>`), or `pkill -f .local/bin/loopyard`
  misses it and the "removed while away" case never happens.
- `JS.focus()` on a prefilled box leaves the caret at the start in Chrome
  and WebKit, so typing goes in front of the path. Focus from the hook
  (`Picker`, `data-take`) and set the selection to the end.
