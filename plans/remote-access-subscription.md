# Paying for remote access (decided 2026-12-11, per person 2026-12-14)

Remote access is each person's own: an App Store subscription, monthly or
yearly, a week free for someone new, that lets the person who bought it
(their Apple Account) reach this Loopyard from other networks on all their
devices, and covers them on their other Loopyard servers too (the shop
decides how many; the page promises no number). Everyone else on a server
subscribes for themselves. Bought in the app; a browser says so and offers
Launch the app. The App Store calls it "Server Pack"; the page's own words
are remote access, working from anywhere.

One product pair, one subscription group: `ai.loopyard.app.remote.monthly`,
`ai.loopyard.app.remote.yearly` (`Loopyard.Remote.Shop.products/0`). No
slots, no moving a subscription between servers, no purchase token.

## Who does what, one job each

| Part | Job |
|---|---|
| The app (Hyperkit `shellPurchases`) | the App Store: products in its own words, the purchase sheet, the customer's current subscriptions as Apple signed them. |
| `Subscribe` hook (app.js) | a bridge only: says whether there is a store and what it sells, hands on every receipt on opening, after buying, restoring or managing, and when the store says something changed. |
| `LoopyardWeb.RemoteStore` | the hook's events for both pages: receipts go to the shop as the signed-in person's. |
| `Loopyard.Remote.Shop` | the shop's client: hands receipts and the pin to loopyard.ai, keeps what it said. |
| `Loopyard.Remote.Paid` | until when each person (by id) is paid, from the shop's answer only. Settings `remote_paid`. |
| `LoopyardWeb.RemoteGate` | who may use this Loopyard through the relay: `covered?/1`, the plug, the on_mount; the ports' door asks it. |
| `LoopyardWeb.RemoteLive` (`/remote`) | the connection: off, on with its address, or not on yet for want of a subscription; one action, Turn on remote access. Each person's own state under "Your remote access". |
| `LoopyardWeb.RemoteSubscriptionLive` (`/remote/subscription`) | the page that sells it: headline, plans and Subscribe above the fold, then what you get, the drawing, the small print, Restore. |
| The shop (loopyard.ai, private) | all commerce: checks Apple's signature, decides who and which servers are covered, hears renewals from Apple, tells the relay. |
| The relay (private) | entitlements only. No commerce. |

## The shop's contract

    POST <shop>/commerce/apple/receipts  {"pin": "<this server's pin>", "receipts": ["<JWS>", …]}
    200 {"place": {"product": id | null, "until": ms, "for": "everyone" | "subscriber"} | null,
         "reason": sentence | null}
    422, 429 {"error": "<sentence>"}

`receipts` are the person's current subscriptions among the two ids (may
be empty). `for: subscriber` is that person's own subscription covering
them here: kept on them (`Paid`). `for: everyone` is a place the operator
gave the server (the owner's own servers have these): everyone on it is
covered. `place: null` with a receipt: the shop's `reason` is shown calmly
with Manage. The server's half of the last answer is kept as
`remote_place` (`%{product, until, for}`, or `false` for "answered, no
place"); receipts are never kept.

## The gate

Through the relay (`LoopyardWeb.Remote.relayed?`), a signed-in person who
is not covered is taken to `/remote/subscription` from every page (the
plug after the front door, an on_mount in the `:app` live session, so live
navigation too) and refused at forwarded ports (`Ports.Door.admit?/2`, a
402 page with the way to the subscription). Covered means: the server has
never heard from the shop (fails open in that one case only), or its
place is for everyone, or the person's own paid-until is less than three
days gone (a renewal not heard of yet). Direct access is never gated, and
the owner is not special.

Still reachable uncovered through the relay: everything outside the front
door (`/welcome`, `/join/…`, `/watch/…`, static files), and
`/remote/subscription`, `/signout`, `/hello`, `/devices/new`,
`/people/devices/new`, `/app/arrived/…`, `/probe`.

Paid-until is refreshed whenever the person's app opens Remote access or
the subscription page (the hook hands their receipts on mount), which is
where the gate sends an uncovered person.

## The flow

Remote access, off: Turn on remote access. On Loopyard's relay with no
place, the relay says "not let in" and the page goes on to
`/remote/subscription`. Back returns to Remote access, which then says
"Remote access is not on yet" with the same action (a link to the
subscription page) and Leave it off. Subscribe opens the system's sheet
("Subscribe in the App Store to finish."); the receipt goes to the shop
("Subscribed. Turning on remote access…"); given a place the page turns
remote access on if it was off (an owner only) and goes back to Remote
access, now on with its address and "Paid until …" with Manage.

Rules the owner set: the relay holds no commerce; a refund ends it at
once; prices are never written in this repository (the page shows the App
Store's own words); the purchase is above the fold on a phone.

Still open:

- **Signing in at loopyard.ai** with a list of your servers: later, with
  Stripe. That is when the shop gets a database.
- Hand-granted servers (`mix relay.grant`) are let in by the relay; the
  shop should answer `for: everyone` for them, or their people are gated.
