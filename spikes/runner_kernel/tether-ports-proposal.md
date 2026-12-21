# Draft issue: byte streams over a Tether connection

## What exists

A Tether connection today has four layers, all inside one TLS 1.3 socket:

1. **Connection.** TLS 1.3, each side's key checked, then Tether's own
   handshake: revisions of the handshake each side speaks (the highest in
   common is used), the protocol's name and versions, each side's largest
   frame, all covered by the proofs.
2. **Framing.** A frame is a 4-byte length and one ETF term. A message
   over 64 KB goes as `{:part, bytes}` frames of 64 KB, interleaved with
   other frames, so a ping or an acknowledgement waits behind one part,
   never a whole message. At most 64 messages are in parts at once.
3. **Delivery.** Calls are answered, or the caller is told the call was
   never sent, or that the outcome is unknown. Casts are acknowledged once
   handled and kept to a window of `{count, bytes}`. Nothing is resent.
4. **Handlers.** Function clauses that match plain data.

Under (2) there is no byte stream to expose. Every message is built
whole in memory, sent, and decoded whole (`docs/limits.md`). Streaming
the bytes of an IO in bounded parts is issue #84.

## Proposal

Add **streams**: ordered byte streams opened over an established
connection, like a socket. The usual shape in Elixir would be
`{:ok, stream} = Tether.open_stream(peer, meta)` on one side and a
handler callback `handle_stream(meta, stream, peer)` on the other, then
`Tether.Stream.send/2`, active-once delivery of
`{:tether_stream, stream, data}`, `close/1` (half-close) and `reset/2`.

What it needs that messages do not have:

- **Stream ids** in a new frame type, `{:data, id, bytes}`, and
  open / accept / refuse / close / reset frames.
- **Per-stream flow control.** Credit in bytes granted by the reader,
  as in HTTP/2's WINDOW_UPDATE or AMQP 1.0's link credit. Without it,
  one slow reader blocks every stream and every message, because they
  share one TCP connection.
- **Limits.** Open streams per connection, bytes buffered per stream and
  per connection, and an idle timeout. Each needs a refusal reason.
- **Fairness.** A round-robin writer across streams and messages, with
  the same 64 KB slices that parts use now. That bounds head-of-line
  blocking at the Tether level. TCP's own head-of-line blocking stays: a
  lost packet stalls every stream. Something sensitive to that should
  open a second connection.
- **Semantics.** Streams are not messages. They get no acknowledgement
  beyond credit, and when the connection drops, every stream is reset
  and nothing is replayed. The application decides how to resume, for
  example from an offset it keeps.

## Keeping the core stable

A peer could leave streams out, so streams should not change revision
5's handshake. One option is to advertise them in a later revision's
hello, at its end, as the handshake already allows. If either side
leaves streams out, `open_stream` returns `{:error, :unsupported}` and
everything else works as before. Then adding streams is not a wire
break for peers that never use them. That matters to anyone who
installs a Tether peer they cannot easily replace.

## Naming

`Port` already means an OS process in Erlang and Elixir, and "port" is
also a TCP port. `Tether.Stream` reads well and says "ordered bytes",
which is what this is. `channel` suggests messages, and `pipe` suggests
something one-way.

## Who would use it

Applications that now carry TCP forwarding or file transfer as their own
`data` / `ack` / `close` messages, with their own window on top of
Tether's casts. With streams they would get credit-based flow control
and no per-message encoding cost. Small payloads of a few MB fit in a
message today and need nothing new.
