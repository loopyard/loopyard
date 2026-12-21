# Remote access: identities, pairing, encrypted links, and the relay

**Status:** step 1 built on branch `remote-access` (Dec 8 2026):
- TLS beyond loopback, the server's key, runners pinned to it
  (`Loopyard.ServerKey`, `Loopyard.Pin`, `LoopyardRunner.Link`).
- Password checks throttled per address and capped in concurrency
  (`Loopyard.Throttle`).
- Connect a phone: `loopyard://connect?url=…&key=…&name=…` as a QR code on
  `/connect` and in the terminal at start-up (`Loopyard.Connect`).
- App side (apps repo, branch `remote-access`; Hyperkit branch
  `server-trust`, `ShellConfiguration.trustServer`): pin per origin, the
  connect link with a confirmation, a QR scanner, a hard refusal on a wrong
  key. The password is still the front door: device keys and pairing
  (step 2) replace it next.
- The relay, as a proof of concept (`packages/relay`, `Loopyard.Remote`,
  `--relay`): see "The relay, built and shown" below.
- **Sign-in without passwords (Dec 8 2026, "SaaS free"):** people and
  devices (`Loopyard.People`), one-time links for the first owner, invited
  people, more devices and joining machines (`Loopyard.Links`,
  `/join/:code`), allowing a device by the six digits it shows
  (`Loopyard.Pairing`, `/welcome`), the People page, `loopyard server link`
  for the way back in. The password, its throttle and `--lan`'s open door
  are gone. A machine joins with one line and a code, and is let in only
  when an owner allows it (`LoopyardRunner.Join`, `runner install`); see
  "Machines, phase 1" and "phase 3" below for how that changed on Dec 18
  and Dec 19. Forwarded ports are behind
  TLS, sign-in and a cookie strip (`Loopyard.Ports.Door`). A device holds a
  secret in its session cookie, kept here as a hash; hardware-held device
  keys are still to come. Documented at loopyard.ai/docs.
- Not done from that list: the app has no way to carry a sign-in link (it
  signs in by code); `runner install` has only been run by tests, never on a
  second Mac; nothing has been walked on a real phone.

## The relay, built and shown (Dec 8 2026)

`packages/relay` is the relay and the server's end of it, with no Loopyard
in it: `Relay.Server` (two listeners), `Relay.SNI` (the name out of a TLS
hello), `Relay.Splice` (two sockets as one pipe, with back-pressure),
`Relay.Client` (dials out, proves the key, a fresh connection per visitor),
`Relay.Admission` (who may have a name; `Open` is first come) and
`Relay.Mitm` (a relay that cheats, for showing only). `Loopyard.Remote` is
Loopyard's use of the client.

Shown on one Mac, with `*.lvh.me` (which resolves to loopback) standing in
for `*.loopyard.dev`, a relay on 4443/4444 and a Loopyard that listened on
`127.0.0.1` only:

| Through the relay | Result |
|---|---|
| pinned curl, right password | in |
| no password / wrong password | 401 |
| wrong key | curl stops before sending (exit 90) |
| `3000.brad.lvh.me` | reaches `brad` |
| a name nobody holds; plain http | closed |
| a browser: pages, and the live connection (`wss://`) | work |
| a real runner, joined with the page's own command | attached |
| the app in the simulator, by a connect link | reached the server (its password prompt) |

Then the relay was swapped for one that cheats, with the same relay key and
names (an operator turned hostile): it answered visitors itself.

- The pinned curl and the real runner saw another key and sent nothing
  ("the server there did not prove it holds the key this runner joined;
  nothing was sent to it"). The relay logged a visitor who "left without
  saying anything".
- A client that checks nothing (`curl -k`; a test browser told to ignore
  certificates) gave it the password and page tokens in the clear.
- With the honest relay back, the server and the runner re-attached by
  themselves.

So: **for anything that holds the server's key, the relay is trusted with
nothing.** For a plain browser the certificate is the only check, which is
the next section.

## The relay on Fly (Dec 8 2026)

Deployed: Fly app `loopyard-relay` (org rocketshipio, sjc, one machine that
never stops, a 1 GB volume at `/data` for its key and the names),
`packages/relay/fly.toml` + `Dockerfile`, started by `Relay.Application`
from `RELAY_*` variables. 443 and 4444 are plain TCP services with no
handlers, on a dedicated IPv4 `37.16.18.220` and IPv6
`2a09:8280:1::246:d850:0`. Its key: `sha256//yDfTGW7TXFszhqLmj0ByZKqgGTDCoqqVbaM6p/igVp0=`
(kept across deploys). Names are limited to `brad,test1,test2,test3`
(`RELAY_NAMES`) until they are sold.

Shown from this Mac over the internet, with a throwaway server on
`127.0.0.1:4161` attached as `test1` and curl told where
`test1.loopyard.dev` is (`--resolve`, since DNS is not pointed yet): right
key and password in (0.39 s); no password 401; wrong key refused before
sending; `3000.test1` reaches it; an unknown name closed; IPv6 works; after
a redeploy the server re-attached by itself.

To do, in order:
1. DNS at Namecheap: `A * → 37.16.18.220`, `AAAA * → 2a09:8280:1::246:d850:0`.
2. Real certificates. `.dev` is HSTS-preloaded, so a browser will not open
   a `*.loopyard.dev` name on the server's own certificate at all, with no
   way past. Until then: the app and runners (they check the key). Route:
   ACME TLS-ALPN-01 answered by the server through the relay (no DNS API
   needed, one certificate per name), or DNS-01 once DNS is somewhere with
   an API.
3. PROXY protocol for visitors' addresses; per-address limits at the relay.
4. `Relay.Admission.Paid`.

## How trustless, exactly (review, Dec 8 2026)

| Who connects | What a hostile relay (or whoever takes it, or its DNS) can do |
|---|---|
| app, runner (hold the server's key) | take the server offline. Nothing else. |
| browser on `brad.loopyard.dev` | get a certificate for the name from a public authority (it controls the DNS the authority checks) and stand in the middle. Detectable, not preventable. |
| browser on the owner's own domain | take it offline only: the owner controls the DNS. |

A browser cannot be made to check a key: the page that would show a PIN is
served by whoever answered. So the PIN-compare of pairing does not protect a
browser from a relay holding a valid certificate, and no design on a domain
the service owns can. What is done instead, all of it:

1. **Certificate Transparency watch**, on the server and independently by
   the apps: every certificate ever issued for the server's names is public;
   one the server did not ask for raises an alarm on every device.
2. **CAA with `accounturi`** per server name (the server's own ACME
   account): no other account or authority may issue. The service could
   change the record, so the server also **watches its own DNS** (CAA, A,
   TXT) from outside resolvers and alarms on change.
3. **Sensitive actions need a device with a key.** A browser session can
   work; approving a device, inviting a person, changing accounts or remote
   access asks for Allow on an app. A stolen browser session is then bounded.
4. **Bring your own domain** for those who want a browser to be trustless
   too: the relay only routes it.
5. Say it plainly in the product: the app is the strong way in; a browser
   is the convenient one.

Other points from the review, with what was done:

- **Loopback is not the owner.** A page elsewhere could give its own name
  this machine's loopback address (DNS rebinding) and drive the server with
  no password. Fixed: plain http answers only to names that can only mean
  this machine (`LoopyardWeb.Hosts`). Everything through a relay also
  arrives from loopback, which is why nothing may trust it.
- **Through a relay there is always a password** until device keys replace
  it (`Application.relay_door/2`): `--lan`'s "no password" must never reach
  the internet.
- **Wrong-password waits were per address**; an IPv6 network now waits as
  one. Behind a relay every visitor has the relay's address, so the relay
  must pass the real one: **PROXY protocol v2** in front of each visitor's
  bytes (Fly's `proxy_proto` handler gives the relay the visitor's address;
  the relay passes it on; the server believes it only on the relay's
  listener, and only for rate limits, never for access).
- **The relay is where unauthenticated load lands.** Each visitor costs the
  server a connection and a TLS handshake. Caps: streams per name (256,
  built), and to add: new connections per visitor address per second at the
  relay, and a ceiling on the server's side.
- **App: https never falls back to http for another machine**; the connect
  sheet leads with the address (fixed). Seen and left: while the app's
  password prompt waits, the page behind times out and says "Nothing
  answered" until signed in; it goes when device keys replace the prompt.
- **Pairing, to keep in the design:** one request per code (a second
  redemption voids both), the PIN bound to the code, the server's key and
  the new device's key; a pairing request cannot be made without a live
  code; Allow only on a device with a key.
- **Forwarded ports** are still raw TCP with no door of their own on the
  LAN, and are not carried by the relay. They get their door with device
  keys (step 2), and names under the server's (`3000.brad…`, which the relay
  already routes to `brad`).
- **The session cookie** is not marked Secure, because loopback is plain
  http. Device sessions replace it.

## On Fly, with loopyard.dev

- DNS: `*.loopyard.dev` and `loopyard.dev` → the relay app's dedicated IPv4
  and IPv6. (Ask for a place on the Public Suffix List early: it takes
  weeks, and gives each customer their own cookie boundary and Let's Encrypt
  limits.)
- `fly.toml`: port 443 as a **TCP service with no `tls` handler** (Fly then
  passes the bytes through untouched; with the `tls` handler it would
  terminate, which is exactly what must not happen), plus `proxy_proto` to
  learn the visitor's address; the tunnel port as a second TCP service (or
  the same 443, told apart by the name `relay.loopyard.dev`).
- One machine to start. More regions need only a shared answer to "which
  machine holds `brad`'s connection" (Fly's private network; `:pg` or a
  registry over Erlang distribution) and a hop between machines.
- The relay's own certificate (for the tunnel port) from Let's Encrypt, so
  servers check it the ordinary way; `--relay-key` stays for a relay of
  one's own.
- `Relay.Admission.Paid` (Stripe: a name belongs to the account that pays
  for it; the webhook flips it), `PUT /acme-txt` for the server's wildcard,
  and the sslip-style answers for LAN names, in the website app beside the
  relay.

## The architecture in one rule

**Everything is TLS 1.3 to the server. The server proves itself with its one
pinned key; every client proves itself with its own key, checked against the
server's one list.** Same protocol, same key type (P-256), same pairing
(QR/link → PIN → Allow), same list, same Revoke, whatever the route (LAN,
Tailscale, relay all carry the same end-to-end session).

| Client | Checks the server by | Server checks it by |
|---|---|---|
| phone / Mac app | pinned server key | device key (mutual TLS) |
| runner machine | pinned server key | machine key (mutual TLS) |
| browser | Let's Encrypt certificate | device cookie set by pairing (client certs are unusable in browsers) |
| server → relay tunnel | relay's certificate | server key (mutual TLS) |

Four modules in Loopyard: the server's identity (key, certificates), the trust
list (people, devices, machines, epoch, revoke), pairing, and one gate every
connection passes. The relay is a pipe.

## The promise

The person never deals with certificates, DNS, router settings or a VPN.
What they do, ever:

| Moment | They do | Underneath |
|---|---|---|
| First launch | nothing | the server makes its keypair and a LAN certificate |
| Add a phone or browser | scan a QR code, check a PIN matches, tap Allow | device keypair made and approved, server key pinned |
| Add a machine | paste one command, check the PIN, tap Allow | runner keypair made and approved, server key pinned |
| Remote access | in the Mac app: sign in to loopyard.ai, pay, pick `brad` | server registers; gets and renews its own certificate |

**No usernames, no passwords, no emails, no "forgot password".** A person is
the devices they hold; each holds a key that never leaves it. The only thing
anyone types is a display name. The existing shared password
(`Loopyard.Password`) is retired when pairing ships; on upgrade the app
offers "Add your phone" instead. No passkeys either: they are bound to a
hostname (none on IPs, `localhost` separate), so one person would need a
login per route. loopyard.ai billing signs in with Sign in with Apple.

**Hostnames and IPs route; keys authenticate.** Never decide access by
`Host`, source IP, "on the LAN" or "from localhost". The relay tunnel ends on
this machine, so every relayed request arrives from loopback: today's "no
password, so listen on loopback only" protection would silently become
"open to the internet". Every request and connection proves a device key;
the server is recognised by its pinned key.

App keys (Secure Enclave) are not tied to a hostname: one paired phone uses
the same key on LAN, Tailscale and the relay. A browser's key is per origin,
so browsers get ONE canonical address (`brad.loopyard.dev` when remote access
is on, else the LAN address); a browser on two addresses is two devices.

Remote access works **without** the paid service, wherever a device can reach
the server (LAN, Tailscale, VPN, an open port). The service sells convenience
(`brad.loopyard.dev` from anywhere, ports included), never "the secure
version": the security model is the same with or without it.

Bring-your-own, for those who want it (optional, done once):
`loopyard server tls --cert … --key …`, or their own domain in place of
`brad.loopyard.dev`.

## Nothing invented

SSH's trust model, Tailscale's device approval, Bluetooth's numeric
comparison. No custom cryptography: only `:ssl`/`:public_key`, CryptoKit and
WebCrypto.

| Piece | Known as | Standard |
|---|---|---|
| devices pin the server's key | SSH `known_hosts` | TLS 1.3, SPKI pin |
| server's list of device keys | SSH `authorized_keys`, Tailscale node keys | mutual TLS with self-signed client certs, matched by key |
| key never leaves the device | Secure Enclave | CryptoKit P-256; WebCrypto non-extractable |
| approve on another device | TV sign-in codes | OAuth 2.0 Device Authorization Grant (RFC 8628) shape |
| matching PIN | Bluetooth numeric comparison, Signal safety numbers, Matrix SAS | SHA-256 over the transcript, 6 digits |
| browser session | web login | `HttpOnly; Secure; SameSite` cookie bound to the device |
| sign out everywhere | "log out all sessions" | session epoch |
| relay | sniproxy | TLS SNI routing |
| certificate | Let's Encrypt | ACME DNS-01 (RFC 8555) |
| mis-issuance watch | CT monitoring | RFC 6962 |

## Links as well as QR codes

A QR code is a link: `https://brad.loopyard.dev/pair#<code>` (or the LAN
address), opened in the app (universal link) or a browser. The code is in
the fragment so it never reaches a server log or history. Opening the link
must not consume it: link previewers (iMessage, Slack, mail scanners) open
links. The code is redeemed only by an explicit POST with the new device's
public key, after the person taps Pair; PIN + Allow still apply.

Admin invites: approve-on-arrival (default; a leaked link still needs the
owner's Allow) or pre-approved (Tailscale auth-key style: single use, hours,
scoped to a role; treat like a password while live). An invited person adds
only their own devices, under their `person_id`, never above their role.
Only owners/admins invite new people.

## Where things stand (what this replaces)

- One shared password (`Loopyard.Password`, HTTP Basic); the "who" is a name
  typed at `/hello` (`LoopyardWeb.Me`).
- Runners join with a bearer machine token in a header. Given an `http://`
  URL, the link is plain `ws://`, and it carries the join token, every
  transcript, the port tunnel, and **the Claude account tokens handed to each
  process**. On a plain LAN that can be sniffed today.
- Forwarded ports (`Loopyard.Ports`) are "as open as Loopyard's own": no auth.

## 1. One encrypted transport

Every client ends its TLS at the mothership, however the bytes travel:

```
phone app ─┐
browser   ─┼─ TLS ──▶ (LAN │ Tailscale │ relay) ──▶ mothership
runner    ─┘
```

- The mothership has one long-lived keypair (kept in the home, 0600). It
  serves HTTPS/WSS with a self-signed certificate on that key, and later the
  Let's Encrypt one on **the same key**, so pins survive renewals.
- Pinning the server's key at pairing means apps and runners never need a CA
  and never see a warning.
- Each runner machine has its own keypair in place of the bearer token. The
  runner authenticates by key over TLS, so nothing reusable is on the wire.
  Revoke = delete its public key. **Built (Dec 18, direct; Dec 19, through
  the relay):** the machine link, Tether over TLS 1.3 (`Loopyard.RunnerLink`).
- The command carries the pin:
  `curl -fsSLk --pinnedpubkey 'sha256//…' https://<addr>/machines/join/<code> | bash`.
- Plain HTTP stays only on loopback (the Mac app on the same machine).
- Plain browsers on the LAN get a self-signed warning; there is no way round
  that without a real name. The apps don't hit it (pin), and with remote
  access on the browser can use `brad.loopyard.dev` at home too. Show a
  one-time explanation page for the rest.

## 2. Identities and devices

Authoritative on the server. loopyard.ai knows nothing of them.

```
Person   id (random, never changes), name, role: owner | member, created_at
Device   id, person_id, name, platform, public_key,
         created_at, last_seen_at, revoked_at
Machine  (exists) + public_key
Pairing  one-time code hash, kind (device | machine | person),
         person_id?, created_by_device, expires_at (~2 min), single use
```

- `person_id → device_id → a key only that device holds` (Secure Enclave on
  iOS/macOS, non-exportable WebCrypto key in a browser).
- No passwords, no emails. The first person is the owner, made on first
  launch. The Mac app on the server's own machine is the owner's first
  device by way of a local token file (like `machines/local.token`).
- Re-pairing a revoked device makes a new `device_id` under the same person.
- Chat attribution, presence and permissions use `person_id`; `/hello`'s name
  becomes the person's name.
- Members (later): use agents; cannot manage accounts, machines, remote
  access or people. Build the model now, ship owner-only first.
- Settings → People & devices: last seen, Revoke.
- Recovery: the owner's Mac is the root of trust and can revoke and re-pair
  everything.

## 3. Pairing (QR + PIN + Allow)

1. A trusted device shows **Add a device**: a QR code with the server's
   addresses (LAN first, then `brad.loopyard.dev`), its key pin, and a
   one-time code.
2. The new device scans, makes its keypair, sends
   `{code, public key, name}`.
3. Both screens show a PIN **derived** from the code, the server's key and the
   new device's key (e.g. `482 913`).
4. The person checks they match and taps **Allow** on the trusted device.

- Someone who photographs the QR code gains nothing: the code is single use
  (your phone sees "already used", the Mac shows a stranger's device), two
  redemptions of one code reject both, and their PIN cannot match because it
  is bound to their key. Approval needs a device you already trust.
- Allow is never the default button. Deny explains that nothing was granted.
- Any of the owner's trusted devices may approve, not only the Mac.
- The same flow adds a browser (PIN on the page) and a runner machine (PIN in
  its terminal).

## 3a. Adding machines and reaching the server with almost no effort

### Machines, phase 1: direct links (built Dec 18 2026)

- **One line.** Add a machine is one tap: it makes a code that works once,
  for an hour (`Loopyard.Machines.invite/1`), and shows
  `curl -sSLk --pinnedpubkey 'sha256//…' https://<addr>/machines/join/<code> | bash`
  with a Copy button (no `-f` since Dec 19: a refusal is a script that
  says why, which `-f` used to swallow into "curl: (22) … 404"). The address is the one the page was opened at, or the
  server's first network address when opened on its own machine or through
  the relay. Nothing is asked first: the machine names itself
  (`scutil --get ComputerName`), shows on the page by itself when it joins,
  and is renamed on its own page.
- **The script** (`GET /machines/join/<code>`, which does not spend the
  code) works out the system and chip, fetches the server's build pinned,
  installs `~/.local/bin/loopyard`, and runs `runner install` with
  `--link` and `--join`, so launchd keeps it going. `sh` and `bash` both
  read it. `LOOPYARD_RUNNER_FOREGROUND=1` runs the runner in the terminal
  instead. On Linux it says joining that way is not built yet, and stops.
- **The join.** The runner makes the machine's own key
  (`LoopyardRunner.MachineKey`, `machine.pem`, owner-only) and posts the
  code, the name and the key's certificate to `POST /machines/join/<code>`,
  pinned. Since Dec 19 that spends the code on a request, not a place:
  "phase 3" below.
- **The machine link.** Tether over TLS 1.3 on the server's port plus two,
  where it listens. The server shows its own certificate; the runner holds
  it to the pin inside the TLS handshake, before it shows its own
  certificate or says anything. The runner shows its machine's
  certificate; the server looks the key up. No bearer token, nothing secret
  on the wire or in a hello. Everything above the link is the code the local
  runner's socket file uses.
- **The kernel link** (branch `runner-kernel`, `docs/loopyard-v2.md`,
  Kernel). The program a machine installs boots a kernel that keeps a
  second link one port above the machine link (the web port plus three),
  with the same key and the same pin, over which it is handed the
  runner as a bundle. Through the relay it names `loopyard.kernel` by
  ALPN and is handed to a loopback listener, as runners are by
  `loopyard.wire`; served only while remote access is paid for. A
  firewall in front of a server must pass both ports.
- **Turned away as too old,** a runner fetches the server's build pinned,
  checks it starts, renames it over its own program and stops; launchd
  starts the new one.
- **The page** says how each machine is linked: "Direct, from <its address>".

### Machines, phase 2: through the relay (built Dec 19 2026)

- **What the relay carries.** Its public port (443) carries any TLS
  connection sealed, by the name in the hello, to the server holding that
  name; the server's end (`Relay.Client`) picks one of its own listeners for
  it. Nothing else reaches a server through it, and nothing needed changing
  there: the relay never knew which listener a visitor went to.
- **The transport.** The runner dials `<name>.loopyard.link:443` and names
  `loopyard.wire` in its TLS hello by ALPN. The server's end reads the hello
  (in the clear, `Relay.Hello`) and hands it to the machine link's relayed
  listener on loopback (`RunnerLink.start_relayed/1`, started and stopped with
  remote access) instead of to the web; `acme-tls/1` goes to the certificate
  proof the same way (`alpn_target`, which replaced `proof_target`). TLS is
  end to end, so the machine proves its own key exactly as on the direct link
  (client certificate, looked up by `Machines.by_key/1`) and the server its
  key to the runner's pin. A machine has one identity on both paths; the
  runner WebSocket (`LoopyardWeb.RunnerSocket`) and join tokens for machines
  are gone. The relay sees the name, the label `loopyard.wire` and the sizes;
  one that answered for the server itself would see only the runner's TLS
  hello: the runner ends the handshake at the wrong key, before its own
  certificate or anything of Tether's.
- **Direct first.** The command gives `--link` and, with remote access on,
  `--relay`; the server also says its relay to every runner elsewhere as it
  attaches and when it changes (`relay_at`), and the runner keeps it. It
  dials directly, falls back to the relay after 15 s, and tries directly every
  minute while on the relay, moving over once that is up. A line made
  through the relay works from anywhere.
- **The gate.** Through the relay, a machine is let in only while remote
  access is paid for, by the people rule (`Loopyard.Remote.Paid`): never
  heard from the shop, a place for everyone, or any owner's own subscription
  within its three days' grace. Machines are the owners', so a member's does
  not count. Asked at each hello; refused, the runner is told
  `{:refused, :needs_remote_access}` (Tether's own refusal would reach it
  only as `:not_allowed`), says so once and tries again every minute, and the
  Machines page says "Through the relay needs remote access", linking to the
  subscription. A shop answer that leaves machines uncovered lets every
  relayed machine go at once, to meet the gate again. Direct links are
  never gated.
- **The page** says "Direct, from <address>" or "Through the relay".

### Machines, phase 3: allowed by hand (built Dec 19 2026)

- **Asking is not being in.** The runner's post makes a request
  (`Loopyard.MachineRequest`, kept under `machine_requests/`), bound to the
  key it showed, with the Mac's name, model and macOS, how it came ("Direct,
  from <address>" or "Through the relay") and when. The code is spent on it,
  so one line makes one request; the same key asking again (a restart) is
  that request again, another key is turned away. Nothing else changes for
  an unallowed key: it is not in `Machines.by_key/1`, so the machine link
  turns it away at its key check, right after the TLS handshake and before
  any message: it is told nothing, given nothing.
- **Allow, as for a device.** The request is a card in the same part as a
  device asking (`LoopyardWeb.Asking.cards/1`), made one glance on
  2026-12-19: the sentence, one line of the name's facts (model, macOS, how
  and when), one quiet line with the key's last eight characters as
  Terminal printed them (a second look: the command was the owner's secret
  and the request is bound to the key), Allow (which waits a moment after
  the card appears) and Not mine. It is step 2 of Add a machine, live; on
  Machines above the list; at `/machines/asking`; on a machine's page when
  it is that machine set up again; in the column of every owner's pages
  ("<Mac> is asking to join", as a device's asking is); and over a phone's
  Home and places, where the column is not beside the page.
- **The command is there.** Add a machine shows the owner's one live
  command as it opens (`Machines.command/1`): the same on reload, reconnect
  or another device, a new one only once it was used, answered or ran out.
- **Removed is told.** The server says `{:removed, name}` before it closes
  a removed machine's link; the runner says so once, forgets its key and
  stops for good. A key the server does not know is said once and asked
  after every five minutes.
  Only an owner's Allow or Not mine counts (`Machines.allow/2`,
  `refuse/2` check it too); a member sees "Waiting for an owner to allow it".
- **Waiting.** The runner keeps the code, the server's name and when the
  request runs out in `asking.json` (owner-only) and asks after it at
  `POST /machines/join/<code>/wait` with its key's pin; the server holds each
  question up to ten seconds and answers at once when someone decides. A
  runner started again (launchd, a restart) goes on waiting. Not the machine
  link in a waiting state: that would put an unallowed key in front of the
  machine handler.
- **Bounds.** A request runs out an hour after it was made; at most ten ask
  at once; answered and run-out requests are kept a day so a runner that
  was away still hears, then swept.
- **Turned away or run out,** the runner forgets the request and its key,
  says what is left on the Mac and the `rm -r` that removes it, and stops;
  one that launchd keeps takes itself off launchd first, and `runner
  install` (which follows the request in the terminal) does the same.
- **Machines joined before** keep their keys and attach as before: the
  change is only in how a key gets in. The server and the runner need not
  be deployed together: a new join fetches the server's own build.

### After (not built)

- **Linux:** a way to keep the runner going (a systemd user unit) before the
  line joins one.
- **Pooled placement:** putting agents on whichever machine has room, rather
  than the one chosen when an agent is made.
- **Folders from the page:** a machine's folders are its runner's `--path`
  (the line gives the home folder); changing them there is not built.

### The target this started from

Before phase 1: `curl … /install.sh | sh -s -- <name>`, then a code traded
for a join token. Target:

| Task | Effort |
|---|---|
| Add a Mac | open the app → "Join BradsMacStudio?" → Allow |
| Add a Linux box | paste one line → Allow |
| Add a phone | scan the QR → Allow |
| Use it from anywhere | nothing (with remote access on) |

- **Another Mac with the app:** the app browses Bonjour for Loopyard servers
  (the server advertises `_loopyard._tcp` with its name and key pin) and
  offers to join; PIN on both, Allow on a trusted device. Away from home:
  "Join with a code" (scan the QR from a phone).
- **Headless / Linux:** Machines → Add shows one line whose path carries a
  single-use code, so there is no token to paste (built, Macs only: directly
  in phase 1, through the relay in phase 2). The PIN-and-Allow step
  was not built: the code itself, shown only to a signed-in owner and spent
  once within the hour, is the approval.
- **Runner stays joined:** installed as a LaunchAgent / systemd unit, starts
  on boot, reconnects by itself after sleep, network changes and server
  restarts.
- **Server side:** Machines → Nearby lists unjoined Loopyard Macs on the LAN;
  Add sends them a join request that shows the PIN there.
- **Reaching the server:** the app finds servers on the LAN by Bonjour; a
  paired device keeps every route it knows (LAN, Tailscale address,
  `brad.loopyard.dev`) and uses the best that answers, switching without the
  person noticing. Same device key on every route.

## 3b. First run, recovery

- No login on the server's own Mac: sitting at it already means owning it.
  First screen: **Add your phone** (QR → PIN → Allow).
- Headless server: `loopyard server start` prints the pairing QR in the
  terminal, or a one-time setup link.
- Lost your only device away from home: by default you wait until you are
  back at the server. Optional recovery code at setup; nudge to pair a
  second device.
- The app shows the server's name prominently before pairing, so a QR code
  from someone else is noticed (worst case it pairs you to *their* server,
  never them to yours).

**The first device gets in with a one-time code, not a password** (Brad,
Dec 8). Where a password is asked for today (`--bind`, a relay), the server
instead makes a bootstrap code: 128 random bits in the connect QR/link (or a
short typed code with a handful of tries), shown only on the server's own
screen or the terminal that started it, good once and for minutes. The first
device to redeem it makes its key and becomes the owner's; the code is dead.
There is nobody to tap Allow for a first device, so this one code carries
the weight: hence long, once, short-lived, and never shown anywhere but
where the owner is. `Loopyard.Password` and `relay_door/2` go when this
ships.

Someone else in the room can scan the first code too, so the first device
is approved like every other, by the one thing the owner already controls
before any device exists: the machine itself. After the scan the server's
terminal (or the Mac app on that machine) shows the device's name and PIN
and waits for Allow at the keyboard; a server with no terminal is told with
`loopyard server allow` on that machine, over the socket file in its home,
which only someone logged in there can reach. After that the first device
seeds the rest: any trusted device approves the next. One rule throughout:
a code starts a request; something already yours approves it.

Across a restart: the device list and "this code is spent" are both on disk,
so a device stays trusted and a used code stays dead. A new code is made only
when asked for (Add a device), or at start-up when no device has ever been
added; a restart with devices prints nothing to scan. A code someone else
redeemed first shows as "already used" on the owner's phone and as an
unknown device on the Mac, to remove there.

**A name is asked for once, and belongs to a person, not a browser** (Brad,
Dec 8). Today every browser and every app is asked "What should we call
you?" and the name itself is the identity (`LoopyardWeb.Me`, the session's
`name`). With device keys: a person has a generated id; the name is a field
on that person, asked for once, when the first device is approved. A device
added later is never asked. It is told who it now is ("You're Brad") and
shown what the server knows of this device (its name, kind, when it was
added, where it connects from), with the way to rename or remove it. Chat,
presence and the record refer to the person's id, so a rename changes
nothing but the label.

## 3c. Other people: invite, roles, removal

Agents run Claude Code on the machine as its user, so a person who can start
or chat with an agent can read files, run commands and spend the account,
within the folders that machine allows. Inviting a coder is SSH-grade trust;
say so on the invite screen.

| Role | Can |
|---|---|
| owner | everything: people, machines, accounts, remote access |
| coder | agents on the machines and folders granted (`Machines.roots`), billed to the accounts granted |
| viewer | watch agents and chats, send nothing (`/watch` as a real login) |

Invite: People → Invite → role (+ machines/folders/accounts for a coder) →
a link (works through the relay) or QR. Single use, 24 h, cancellable. The
invitee opens it, gives a name, their device makes its key, and the owner
gets "Alex wants to join as a Coder (Alex's MacBook)" → Allow / Deny (PIN for
a call or in person). Their further devices pair from their own devices and
land under their `person_id` with their permissions.

Removal: People → Alex → Remove. All their devices revoked, every live
connection tagged with those devices dropped at once (pages, app, port
streams), their agents stopped (or handed to someone), their pending invites
cancelled. Revoke one device: only that device's connections. Revocation is
instant because nothing is a long-lived bearer: each connection is checked
against the device list, and revoking pushes a disconnect to the live ones.
The person stays as **Removed** so history keeps its author. What they saw,
copied, pushed or changed cannot be taken back: the Remove screen lists the
machines, folders and accounts they could reach, to rotate.

Activity log: joins, approvals (by whom, from which device), last seen.

Order: after single-owner pairing ships; same `Person → Device` model.

## 3d. Trust model, and starting over

Not a key chain. Each device makes its own independent key (nothing is
derived from a parent; a stolen phone exposes only itself). The server keeps
the list of trusted devices and records who approved each
(`approved_by_device`, time): the "chain" is that record, not signatures.
The server is the only verifier, so a list is enough, and revocation is
instant (a signed chain would still need a revocation list). The record
allows "revoke this device and everything it approved", and an audit trail
back to the first device. A real signed chain is only needed for one person
across several servers; add it then, on top.

Revocation levels:

| Situation | Action |
|---|---|
| lost one phone | revoke that device |
| someone left | remove the person |
| not sure who has access | **Sign out everywhere** |
| server disk / backup / key leaked | **Reset the server's key** |

- **Sign out everywhere:** an `epoch` on the server; each device is trusted
  in the epoch it was approved in. Bumping it drops every device and every
  live connection at once. The Mac at the server stays trusted (local);
  re-pair from there. Option: include runner machines or not.
- **Reset the server's key:** the above plus a new server keypair and
  certificates. Every pin breaks, so every device and runner must re-pair
  (as it should). With remote access, re-registering the new key with
  loopyard.ai needs the owner to sign in to loopyard.ai on the Mac, so a
  thief cannot do it. A stolen phone never needs this: phones never hold the
  server's key.

## 3e. No certificate warnings, anywhere

UniFi-style click-through ("accept the self-signed cert") is worse AND less
secure: encrypted but not authenticated, indistinguishable from an attacker's
certificate on first visit, and it trains people to click through. Not
offered.

| Path | Sees |
|---|---|
| Loopyard app, any route (LAN IP, Tailscale, relay) | nothing |
| Browser on `brad.loopyard.dev` or the LAN name | nothing (real certificate) |
| Browser on a bare LAN IP | not offered: "use the app, or turn on a loopyard.ai name" |

- **The app pins.** Hyperkit's `configuration.authenticate` (already used by
  `PasswordGate.swift`) answers the web view's server-trust challenge by
  comparing the server's key with the pin from pairing: match loads with no
  prompt (self-signed is fine), mismatch is a hard refusal with no "proceed".
  Replaces `PasswordGate`.
- **The app signs in by its key.** First version: at launch it signs a
  server challenge with its Secure Enclave key (CryptoKit) and the server sets
  a short-lived session cookie in the web view; revocable at once. Later,
  optionally, real client certificates in `WKWebView`.
- **LAN name with a real certificate (Plex's `plex.direct` trick):**
  `192-168-1-20.brad.loopyard.dev` resolves in public DNS to the LAN IP
  (the SaaS DNS synthesises it from the name, sslip.io style: no per-user
  records); the Mac's `*.brad.loopyard.dev` wildcard covers it. Browsers get
  a green padlock at LAN speed. Routers with DNS-rebind protection (pfSense,
  OpenWrt, some Fritz!Box, UniFi) block it; fall back to the relay name.
  Open question: give every user a free loopyard.ai name for this (DNS + TXT
  only, no relay). Leaning yes.

## 4. Ports use the same auth

The mothership ends TLS for `*.brad.loopyard.dev` too, so it gates each port:

- Paired app: the device's signature, nothing to do.
- Browser signed in to `brad.loopyard.dev`: the port host bounces there,
  receives a single-use ticket, sets its own host-only cookie. Invisible.
- Browser not signed in: the pairing screen (QR + PIN, approve from your
  phone).
- Loopyard's cookie and headers are **stripped** before a request reaches the
  dev server, so a dev server never sees a credential.
- Sharing: an expiring share link per port (like `/watch/:token`), or an
  explicit "public" switch.
- Same on LAN/Tailscale: the gate is on the mothership, not the relay.

## 5. The relay (the SaaS) — as dumb as possible

loopyard.ai holds: account (email, Stripe customer), and per server: subdomain,
the server's public key, account, paid yes/no. Nothing else.

- DNS is one static record: `*.loopyard.dev → relay`. Use a domain separate
  from loopyard.ai, and add it to the Public Suffix List (cookie isolation
  between customers; per-customer Let's Encrypt rate limits).
- The relay never decrypts. It accepts on :443, reads the hostname from the
  TLS ClientHello (SNI), looks the subdomain up in a `Registry`, and splices
  the bytes to that server.
- The server dials out and proves it is `brad` by signing a challenge. To
  start, the relay asks the server for **a fresh outbound connection per
  visitor** and splices the two sockets: TCP does the flow control, and no
  multiplexing protocol is needed. (Multiplex with credit windows later if
  connection setup cost shows up.)
- Certificates: the server gets one Let's Encrypt wildcard
  (`brad.loopyard.dev`, `*.brad.loopyard.dev`) by DNS-01. The SaaS's only
  part is `PUT /acme-txt`, signed by the server's key, scoped to its own
  subdomain.
- Offline: the relay cannot show a branded page (it has no certificate); it
  closes the connection. The apps show their own offline screen.
- Abuse: the relay can't see content, so a report means switching the
  subdomain off.
- Cost: egress, and every byte crosses the relay twice. Cap per plan.

**Composable: a core plus admission.** The relay core knows only
subdomain → server key → connection, and routes by SNI. Whether a server may
register, and may stay online, is one behaviour, `Relay.Admission`
(`admit(claim) :: {:ok, account} | {:error, reason}`,
`allowed?(server) :: boolean`). Implementations: paid (Stripe, ours), open
(self-hosted / open source), enterprise (SAML or OIDC login, SCIM-driven,
admin approval). Nothing else in the relay knows which product it is. Keep it
a separate module/app so it can be open-sourced on its own later.

Registration: Mac app → Settings → **Enable remote access** → loopyard.ai web
sign-in (one-time code) → Stripe Checkout → pick a name → a claim code comes
back → the server sends `{claim, public key}` to `POST /servers`. A Stripe
webhook flips paid on and off.

SaaS surface: sign-in, Stripe Checkout + webhook, `POST /servers`,
`PUT /acme-txt`, and the SNI relay. One Phoenix app plus a few hundred lines
of OTP.

### How trustless

The SaaS **cannot** read traffic, grant access, or impersonate the server to
apps and runners (they pin its key). It **can** take a server offline.

The one gap: it controls DNS for `loopyard.dev`, so it could obtain a valid
certificate for `brad.loopyard.dev` and fool a plain browser, which checks
validity, not keys. Defence: the server watches Certificate Transparency logs
for its names and raises an alarm on every device at any certificate it did
not request. Issuance cannot be hidden from CT.

Pitch: *the service can take you offline; it can't read your traffic or let
anyone in, and if it tried to fool a browser your Mac would tell you.*

## 6. App and server start each other

- The Mac app checks for a server; if none, it starts it through the
  LaunchAgent (`LoopyardRunner.Login`). `server start` opens the app if installed.
- The Mac app ships outside the Mac App Store (Developer ID, notarized): the
  sandbox would not let it start the server.

## App Store

Sell only in the Mac app (not via the Mac App Store) and on the website. The
iOS app stays a free client with no purchase UI or links: it connects to an
address and works the same over LAN, Tailscale or the relay, so it unlocks
nothing paid. Confirm with App Review before launch.

## Order of work

1. **Encrypted transport:** the mothership keypair and certificate,
   HTTPS/WSS everywhere off loopback, runners pinned and authenticated by key.
   Closes the plaintext hole today.
2. **Identities, devices, pairing**, and the gate in front of ports. Replaces
   the password and `/hello`.
3. App and server start each other.
4. The relay: SNI splice, server registration, `PUT /acme-txt`, the
   server's ACME client and CT watch.
5. Billing on loopyard.ai.

## Open questions

- Domain for customer hosts (`loopyard.dev` or another).
- When to turn on members (more than one person per server).
- Share-link expiry defaults, and whether "public port" is allowed on the
  base plan.
- Billing metric: flat per server with a bandwidth cap, or tiers.
