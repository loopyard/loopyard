# Paying for remote access (decided 2026-12-11, five servers 2026-12-14)

A place on Loopyard's relay is an App Store subscription: monthly or
yearly, a week free for someone new, one subscription for one Loopyard
server. Bought in the app; a browser says so and offers Launch the app.

One Apple Account can pay for up to five servers. Apple allows one active
subscription per group, so there are five groups ("slots"), each with a
monthly and a yearly product:

| slot | products |
|---|---|
| 1 | `ai.loopyard.app.remote.monthly`, `ai.loopyard.app.remote.yearly` |
| 2 to 5 | `ai.loopyard.app.remoteN.monthly`, `ai.loopyard.app.remoteN.yearly` |

`Loopyard.Remote.slots/0` owns that list (`products/0`, `slot/1` read it).
More than five is arranged by writing to support@loopyard.ai.

Who does what:

| Part | Knows |
|---|---|
| The app (Hyperkit `shellPurchases`) | the App Store: products in its own words, the purchase sheet, the customer's current subscriptions as Apple signed them. No product ids, nothing about Loopyard. |
| This server (`Loopyard.Remote.subscribed/2`, the `Subscribe` hook, `RemoteLive`) | the product ids, and the token a purchase carries for this server. It hands the shop every receipt and shows what the shop said. It judges nothing. |
| The shop (loopyard.ai, `/commerce/apple/*`, private repo) | all commerce: checks Apple's signature, decides which subscription pays for which server, hears renewals and refunds from Apple, and tells the relay. No database yet. |
| The relay (private repo) | entitlements only: "this pin has a place until T". No commerce. |

The exchange, whenever an owner has Remote access open in the app (on
opening, after buying, restoring or managing, and when the store says
something changed):

    POST <shop>/commerce/apple/receipts
    {"pin": "<this server's pin>", "receipts": ["<JWS>", …], "move": "<product id>"}

`receipts` are all the customer's current subscriptions among the ten ids.
`move` is only sent when the owner chose to take a subscription from the
server it pays for. The answer:

    200 {"place": {"product", "until"} | null,
         "subscriptions": [{"product", "state": "here" | "free" | "elsewhere" | "ended" | "refused",
                            "until", "reason"}]}
    422, 429 {"error": "<sentence>"}

The shop binds a subscription to the pin when one already pays for it,
when `move` names one paying for another server, or when one is free and
was bought for this server. "Bought for this server" is Apple's
appAccountToken: the page passes `account` to `buy`, a UUID made from the
pin (`Loopyard.Remote.account/1`: sha256 of `"loopyard remote access|" <>
pin`, first 16 bytes, version 4 and variant bits set). The shop makes the
same one.

What the page shows, from that answer: the place this server has and until
when, with Manage (the system's page) when this Apple Account pays for it;
otherwise the next free slot's two products in the App Store's words; the
subscriptions paying for other servers, each with "Use it for this server
instead" behind a confirmation; "all five in use" with the address to write
to; the shop's sentence for refused and ended ones, and when it could not
be reached or asked to slow down.

Kept in settings: only `remote_place` (`%{product, until}`, from the last
answer), so a browser and the next visit can say the server is paid for.
Receipts are never kept. The old `remote_receipt` key is no longer read.

Rules the owner set: the relay holds no commerce; a place lasts the paid
period plus 15 days; a refund ends it at once; prices are never written in
this repository (the page shows the App Store's own words).

Still open:

- **Signing in at loopyard.ai** with a list of your servers: wanted, with
  Stripe, later. That is when the shop gets a database.
- **Renewals reach the relay from Apple**, not from this server. The page
  also hands the shop every receipt whenever an owner opens Remote access
  in the app.
- Hand-granted servers (`mix relay.grant`) stay let in without paying; the
  page offers nothing to buy while the relay lets a server in.
