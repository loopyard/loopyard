# Paying for remote access (decided 2026-12-11)

A place on Loopyard's relay is an App Store subscription: monthly or
yearly, a week free for someone new, one subscription for one Loopyard
server. Bought in the app; a browser says so and offers Launch the app.

Who does what:

| Part | Knows |
|---|---|
| The app (Hyperkit `shellPurchases`, 0.35.0) | the App Store: products, the purchase sheet, Apple's signed receipt. No product ids, nothing about Loopyard. |
| This server (`Loopyard.Remote.subscribed/1`, the `Subscribe` hook, `RemoteLive`) | the product ids, and that a receipt goes to the shop with this server's key pin. It judges nothing. |
| The shop (loopyard.ai, `/commerce/apple/*`, private repo) | all commerce: checks Apple's signature, hears renewals and refunds from Apple, and tells the relay. Stripe goes here later. No database yet. |
| The relay (private repo) | entitlements only: "this pin has a place until T". No commerce. |

Rules the owner set: the relay holds no commerce; a place lasts the paid
period plus 15 days; a refund ends it at once; prices are never written in
this repository (the page shows the App Store's own words).

Still open:

- **More than one server.** Apple allows one active subscription per
  group per Apple Account, so a second server cannot buy the same thing
  again. A higher tier, or Stripe on the web.
- **Signing in at loopyard.ai** with a list of your servers: wanted, with
  Stripe, later. That is when the shop gets a database.
- **Renewals reach the relay from Apple**, not from this server. The page
  also hands the shop the newest receipt whenever an owner opens Remote
  access in the app.
- Hand-granted servers (`mix relay.grant`) stay let in without paying.
