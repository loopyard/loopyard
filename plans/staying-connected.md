# Staying connected: one server, any address

How the Loopyard app finds its server, stays signed in, and moves between
home and away by itself. The pages for getting in are in
`plans/getting-in.md`; this is what happens after.

## The rule everything follows

**A Loopyard is its key, not its address.** The computer makes one key and
a certificate on it. Any address that presents that key is that computer:
a LAN address, a Tailscale name, the relay. A web browser cannot check a
key like that; the app can. So the app is the way in from away, and a
browser through the relay is never signed in, unless the owner turns
browser access on (the last section, being tried out).

## Who knows what

| Thing | Where it lives | Secret? |
|---|---|---|
| The server's key (its pin) | The app, per address; the iCloud Keychain list | No. It is in every connect link |
| The server's addresses and name | The app's list of servers, mirrored to the iCloud Keychain | No |
| The pass | The app, in that device's keychain only, filed by the server's key | **Yes.** The one secret the app keeps |
| The session | A cookie in the app's web views, one per address | Yes, and never moved |

## The pass (`LoopyardWeb.Pass`, `Loopyard.People.enter/2`)

A session cookie belongs to one address, so an app signed in at home
arrives at the relay with nothing. Nothing is carried across. Instead:

1. A signed-in app is given a pass: a cookie whose value is
   `<the server's key>.<the pass>`. The pass is worked out, never stored:
   an HMAC of the device and its copy of the app, under a secret worked
   out from the server's private key (`People.pass_for/1`,
   `ServerKey.secret/1`). So it is the same pass every time it is given
   (requests at once can never leave the app holding an old one), and it
   is good exactly while the server is the one with that key. Passes
   worked out from the signing secret, as they first were, are still
   taken, and the app is given the new kind as it shows one.
2. The app reads the cookie and keeps it in the device's own keychain
   under that key: not synchronised, and not in a backup another device
   is set up from.
3. At any other address, the app first checks the server presents the key
   (the TLS handshake fails otherwise and nothing is sent), then sets the
   pass cookie there. The server sees a pass and no session, and gives a
   new session for that address.
4. The app says which copy of itself it is (`_loopyard_install`, a random
   name, not a secret), so the same phone at two addresses is one device
   on the People page. Each address and pane it enters at gets a session
   of its own (the last 32 are kept), and the others keep working.

What follows from that:

- **A pass is for one copy of the app and never makes a device.** The
  server takes it only from the copy it was given to (the install it was
  minted for), and only while the device it was allowed as is still here
  (`People.pass_of/2`, `People.enter/2`). Until 2026-12-12 the pass was in
  the iCloud Keychain and any copy of the app could enter with it as a new
  device: a new iPad was in with nobody allowing it, and removing that
  device would not have kept it out. Now every device is allowed once, by
  someone comparing its six digits and pressing Allow, and removing it
  takes back all it has.
- A pass is only given to a copy of the app that says which copy it is;
  nothing is stored for it, so asking again and again fills nothing.
- A pass is given to a device only as the copy of the app it is recorded
  as, and removing a device makes its pass open nothing
  (`People.remove_device/1`), so a removed device holds no way back. The
  person's other devices keep theirs: removing an old browser at home
  must not sign out the phone that is away, with nobody to let it back in.
- **A signed-in app that became another copy is recorded as that copy.**
  The app names itself (its install), and that name can change under a
  device that did nothing wrong: build 125 stopped reading where older
  builds kept it, and a phone set up from a backup makes a new one. A
  device whose session is good but whose copy is not the one recorded was
  given no pass, with only a log line, and was locked out at the next
  address it reached (2026-12-14: the owner's phone, on changing how it
  connects). Now the session decides: it never leaves the device, so the
  device is recorded as the copy it says it is (`People.installed/2`,
  `device-recopied` in the sign-in log), its old pass opens nothing and
  it is given the new one. A pass alone never does this: one shown by
  another copy with no session is still refused.
- **The server alone decides who is signed out.** A pass that opens
  nothing is left with the app (the sign-in log says why); only signing
  out (`/signout`) takes it. The app never forgets a pass because a cookie
  went missing at some address: on 2026-12-13 a stray Loopyard answering
  at the LAN address, and the app treating a missing cookie as a sign-out,
  locked every app out at once. Forget, on the app's address screen, is
  the only way the app drops one by itself.
- A browser is never given a pass and one it sends is not looked at.
- The pass goes only over https, only to an address whose kept key the
  connection was checked against. It is never sent in the open, and never
  to a server that merely says it is a Loopyard. When the key kept for an
  address is replaced (a connect link for another server at the same
  address), everything Loopyard kept in the app for that address is
  dropped before it is opened: the new server is never shown the old
  one's session or pass.
- Over https the cookies are named `__Host-loopyard_…`. An engine takes
  such a cookie only from the very host it is for, so another customer's
  server under the relay's domain cannot set one in front of ours.
- Entering by pass closes what the device had open under its old secret,
  and starts a session with nothing in it from before.
- The ports' door never passes any of these cookies on to a dev server.

## Where the server is (`_loopyard_at`)

Beside the pass, the server tells the signed-in app what it is called and
every address it is reached at: `k=<its key>|n=<name>|d=<direct
address>|r=<relay address>`. The app files them only under the key the
cookie names, and over a network only if that is the key the connection
was checked against. `d` is straight to the computer on a network of its own, `r` is
through the relay. Said again whenever it changes. The app files them all
under the server's key, so each is only ever opened if what answers there
presents that key: another machine that has a home network's address on
some other network presents another key, or none, and is refused.

## Choosing the way (the app: `Connection.swift`)

This is the app's alone, in native code, because it has to be worked out
exactly when nothing can be asked.

```
no network at all                               -> offline
an address on its own network presents the key  -> direct
else the relay's address does                   -> relay
else                                            -> unreachable
```

- **A connection that works is never moved.** Going to another address
  loads the pages again, and nobody asked for that. The better way is
  looked for only as a window opens or the app comes back to the front,
  when nothing is under way to lose. So an app that came home on the
  relay goes direct the next time it is brought forward.
- An address that stops answering is left for one that answers, and the
  place is carried over (Hyperkit's `movePlace`): the pages open where
  they were. What was typed and not sent is not carried.
- Asked when a window opens, when the network changes, when a page cannot be loaded or loses its server, and
  every eight seconds while nothing answers.
- Direct addresses are given two and a half seconds, all at once; the
  relay six.
- "Asking" is a TLS handshake that checks the key and nothing more.
- Moving to another address is a new stack of pages there, signed in by
  the pass.
- `offline` and `unreachable` keep the address and say which it is: the
  network, or the computer. They are never treated as a wrong address.
- **The person can say which.** Remote access, in the app, has three
  choices under "This device connects": **Automatic**, **Direct only** and
  **Relay only**. Direct only never uses the relay: away from the server's
  network the waiting screen says it can't connect directly, and offers
  the relay with one tap (back to Automatic).
  Each is a `loopyard://route?mode=auto|direct|relay&page=…` link; the app keeps
  the choice per server key and chooses again at once, so Automatic is
  also how to look for the direct way now. The app says its choice back
  in a cookie (`_loopyard_route`) only so the page can mark it; the server
  decides nothing by it.

## What the pages say

The server knows how each request reached it, so it says so, with no
script:

- Remote access: a picture of this device, the relay and the server, with
  an arc over the relay when it is direct, and under it "Direct" or
  "Through the relay", then whether the relay is on.
- Home: the Remote access card says the same, under a lock.
- Devices (`/devices`, `/devices/:id`): each device's way in, "Direct, on
  your network", "Direct, over Tailscale", "On this computer" or "Through
  the relay", with its address, when it was added and last active.

The app's address screen lists each server once ("Your Loopyards"), with
how it is reached now: Direct, Through the relay, No network connection,
Not answering.

## The six digits

The code a new device shows does not rotate, on purpose. It is not a
secret: guessing one lets nobody in, and only a person already signed in
can press Allow. It only names which waiting device is meant: Add a
device shows it beside each device asking, and the person allows the one
whose code matches the screen in their hand. Changing it
every half minute would guard nothing and would move the digits while two
screens are being compared. It is short-lived instead: five minutes, then
the device asks again for a new one. At most fifty devices wait at once,
twenty of them through the relay.

## Turning remote access off

High consequence from away: it cuts off the device doing it. It is asked
about first, and through the relay the word "disconnect" is typed. Whether
the page came through the relay is taken from the door its connection came
in by, not from anything the page says. Remote access is only turned on
from off.

## What is sold, and what could be

Today a subscription lets one **server** onto the relay, however many
people use it. Two people buying for the same server is fine: the relay
lets a server in while any entitlement for its key is active, so it stays
until the last one ends.

Charging per person cannot be done by hiding a button in the app: the
server is the customer's own machine and the app talks to it, so a wall in
either can be walked around. It has to be enforced where the customer has
no hands, the relay. The relay cannot read what it carries, but it could
ask each **app** connection for a token before carrying it, as it asks
each server for its key now. That is the path to per-person pricing and
to metering; it is not built.

## Web browsers through the relay

On Remote access, under the way this device connects: off unless the
owner turns it on. `/remote/browser` is the same page with the name to
ask for offered too, for a relay that answers to another.

- The server asks Let's Encrypt for a certificate for **its own key**
  (`Loopyard.Acme`, `ServerKey.request/1`) and shows that one through the
  relay. The pin is of the key, so the app and runners notice nothing.
  Never ask for one with a new key: every app would be refused.
- The authority is shown the name is this server's with nothing but the
  connection the relay already carries (TLS-ALPN-01): it connects to the
  name on 443 asking for `acme-tls/1`, the relay passes it here unread,
  and for the length of the proof the relay's client hands such a hello
  to a listener that answers with the challenge (`proof_target`,
  `Remote.prove/2`). No DNS record is written and the relay is unchanged.
- The name's domain must let the authority issue: a CAA record that names
  no authority (as `loopyard.link` had, `0 issue "0"`) refuses it.
- While it is on and the certificate is in hand (`Remote.browsers?/0`), a
  browser at the relay's name is a visitor like any other: it can ask to
  be let in with a code, or use a link. Off, it is told to use the app and
  nobody is asked anything.
- What it gives up: a browser trusts the authority and whoever holds the
  name's domain, where the app trusts neither; the sign-in page is open to
  any browser on the internet; the name is published in the public logs
  every certificate goes into.
- Renewed by itself with under a month left (`:renew`, daily). The
  certificate is `tls/remote-signed.pem`; the account with the authority
  is a key of its own, `tls/acme-account.pem`, and names nobody.
- `LOOPYARD_ACME=staging` asks Let's Encrypt's test service, whose
  certificates no browser trusts: for trying the whole path.

## Forwarded ports through the relay

A dev server an agent registered is reached at the same host and another
port, and that is so through the relay too: `https://studio.loopyard.link:4113`.
The server picks the number, from its own range (`--ports`). The relay
answers at a range of ports of its own choosing and says which when a
server attaches (`Loopyard.Remote.ports/0`); a visitor who comes in at
one of them is carried, sealed to the server's key as ever, to the server
they named, which is told the port they came in by. The relay checks only
that the port is in its range and that the server is one attached there,
whose key it proved at attaching. It never sees the certificate a visitor
is shown: in TLS 1.3 that is inside what it cannot read.

The server takes such a visitor at a second way in to that port, on its
own machine only (`Loopyard.Ports.entrance/1`), which always ends TLS
with the server's key, for the server's name at the relay and no other,
and then is the same door as any port (`Loopyard.Ports.Door`): signed in
or sent to Loopyard, and Loopyard's cookies taken off before the dev
server sees the request. The name is the one Loopyard's pages have there,
so the session and the app's pass both get through, and the certificate
is the one shown for those pages: one name, one certificate, every port.

A page is written for whoever reads it (`Loopyard.Ports.reach/3`): the
host it was opened at, and the port. At the relay's name that is offered
to the app, which knows the server by its key, and to a browser only
while "Web browsers" is on; a port whose number the relay does not carry
is offered to nobody there. The app does not know any of this: a link
that leaves the server's address is asked for the server's key, and what
presents it opens in the app (`PortBrowser` in the apps repository).

An earlier form gave each port a name of its own (`4113-studio…`). It
needed a certificate per port for a browser, so it was dropped.
