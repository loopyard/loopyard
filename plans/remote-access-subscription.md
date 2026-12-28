# Paying for remote access: Loopyard Pro (2026-12-11; one server, everyone on it, 2026-12-28)

Loopyard Pro is an App Store subscription, monthly or yearly, a week free
for someone new. It belongs to **one Loopyard server** and covers everyone
who uses it, on all their devices, and its machines. Whoever buys it,
nobody else on that server pays. It pays for what we run for people: today
remote access, the relay. Everything on your own network is free. The shop
quietly lets one subscription cover a few servers; no page promises that.
Bought in the app; a browser says so and offers Launch the app.

"Loopyard Pro" is said only where money is. The feature is still remote
access. Until 2026-12-28 each person subscribed for themselves and the App
Store called it "Server Pack".

One product pair, one subscription group: `ai.loopyard.app.remote.monthly`,
`ai.loopyard.app.remote.yearly` (`Loopyard.Remote.Shop.products/0`). No
slots, no moving a subscription between servers, no purchase token.

## Who does what, one job each

| Part | Job |
|---|---|
| The app (Hyperkit `shellPurchases`) | the App Store: products in its own words, the purchase sheet, the customer's current subscriptions as Apple signed them. |
| `Subscribe` hook (app.js) | a bridge only: says whether there is a store and what it sells, hands on every receipt on opening, after buying, restoring or managing, and when the store says something changed. |
| `LoopyardWeb.RemoteStore` | the hook's events for both pages: a signed-in person's receipts go to the shop. |
| `Loopyard.Remote.Shop` | the shop's client: hands receipts and the pin to loopyard.ai, keeps what it said of this server (`remote_place`), and is the one rule for the relay, `covered?/0`. |
| `Loopyard.Remote.Renewal` | asks the shop by itself, with no receipts: a minute after start, twice a day, and when the relay turns this server away. |
| `LoopyardWeb.RemoteGate` | who may use this Loopyard through the relay: the plug, the on_mount; the ports' door asks it. |
| `LoopyardWeb.RemoteLive` (`/remote`) | the connection: off, on with its address, or not on yet for want of a subscription; one action, Turn on remote access. What pays for it under "Loopyard Pro". |
| `LoopyardWeb.RemoteSubscriptionLive` (`/remote/subscription`) | the page that sells it: headline, plans and Subscribe above the fold, then what you get, the drawing, the small print, Restore. |
| The shop (loopyard.ai, private) | all commerce: checks Apple's signature, decides who and which servers are covered, hears renewals from Apple, tells the relay. |
| The relay (private) | entitlements only. No commerce. |

## The shop's contract

    POST <shop>/commerce/apple/receipts  {"pin": "<this server's pin>", "receipts": ["<JWS>", …]}
    200 {"place": {"product": id | null, "until": ms, "for": "everyone"} | null,
         "reason": sentence | null}
    422, 429 {"error": "<sentence>"}

`receipts` are the person's current subscriptions among the two ids, or
none, which asks for the pin alone. The place is the server's, whoever
asked; `product` is null when the operator gave it. `until` has the shop's
15 days of grace in it. `for` is for servers from before Loopyard Pro.
`place: null` with a receipt: the shop's `reason` is shown calmly with
Manage. The last answer is kept as `remote_place` (`%{product, until}`, or
`false` for "answered, no place"); receipts are never kept.

## The gate

Through the relay (`LoopyardWeb.Remote.relayed?`), while this server has no
place, a signed-in person is taken to `/remote/subscription` from every
page (the plug after the front door, an on_mount in the `:app` live
session, so live navigation too) and refused at forwarded ports
(`Ports.Door.admit?/2`, a 402 page with the way to the subscription).
Covered means: the shop's last answer gave this server a place that has not
run out, or the server has never heard from the shop (it fails open in
that one case only). Direct access is never gated, and the owner is not
special.

Still reachable uncovered through the relay: everything outside the front
door (`/welcome`, `/join/…`, `/watch/…`, static files), and
`/remote/subscription`, `/signout`, `/hello`, `/devices/new`,
`/people/devices/new`, `/app/arrived/…`, `/probe`.

The answer is refreshed by the server itself (`Remote.Renewal`), and
whenever someone's app opens Remote access or the subscription page.

## The flow

Remote access, off: Turn on remote access. On Loopyard's relay with no
place, the relay says "not let in" and the page goes on to
`/remote/subscription`. Back returns to Remote access, which then says
"Remote access is not on yet" with the same action (a link to the
subscription page) and Leave it off. Subscribe opens the system's sheet
("Subscribe in the App Store to finish."); the receipt goes to the shop
("Subscribed. Turning on remote access…"); given a place the page turns
remote access on if it was off (an owner only) and goes back to Remote
access, now on with its address, and Manage for whoever bought it.

Rules the owner set: the relay holds no commerce; a refund ends it at
once; prices are never written in this repository (the page shows the App
Store's own words); the purchase is above the fold on a phone.

Still open:

- **Signing in at loopyard.ai** with a list of your servers: later, with
  Stripe. That is when the shop gets a database.
