# Keeping the reader's place across a reconnect (shelved)

`keep-place-on-reconnect.patch` (beside this) is a first try: the server
remembers the first message on screen (`place/1` in AgentLive's mount, from a
connect param), the client keeps a Map of places per agent and restores after
the redraw.

Shelved because it could not be tested reliably:
- LiveSocket `params` as a function runs for every join, the nested rail's
  too, so the place was sent to the wrong view.
- LiveView does not call a hook's `disconnected()` on a clean close.
- `liveSocket.disconnect()` in a test destroys the views; closing the socket
  with a code often did not reconnect at all.

Start from a test that drops the connection the way a phone does (network
lost, app backgrounded) and reconnects every time, then revisit.
