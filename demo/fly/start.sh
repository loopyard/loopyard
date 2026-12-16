#!/bin/sh
# Every start is a fresh demo: whatever visitors did is gone when the machine
# stops, which it does when nobody is using it. It answers at its own app's
# address, so the same image serves an app of any name.
#
# Fly's proxy speaks https to visitors and plain http to the machine, and
# Loopyard speaks plain http only on loopback, so it listens there and socat
# hands it Fly's connections (`LoopyardWeb.Hosts` answers to --url's name).
#
# Anyone is let in, as an owner of their own, with nobody to press Allow
# (`Loopyard.Demo`). Remote access is on, against Loopyard's own relay, with
# a key made fresh at every start: the relay has not let that key in, so the
# Remote access page offers the subscription, as App Review needs to see.
set -e
D=/root/loopyard-demo
rm -rf "$D"
python3 /opt/demo/seed.py "$D"
cd "$D/home"
export HOME="$D/home" PATH="/opt/demo:$PATH"
export LOOPYARD_DEMO_LETS_ANYONE_IN=every-visitor-is-an-owner
# Only once Loopyard answers: a woken machine's first request then waits in
# Fly's proxy instead of reaching a forwarder with nothing behind it (a 502).
(until python3 -c 'import socket; socket.create_connection(("127.0.0.1", 8081), 1)' 2>/dev/null; do
  sleep 0.2
done; exec socat TCP-LISTEN:8080,fork,reuseaddr TCP:127.0.0.1:8081) &
exec loopyard server start --home "$D/state" --port 8081 \
  --url "https://${FLY_APP_NAME:-loopyard-demo}.fly.dev" --ports 4200-4219 --path "$D/home" \
  --relay loopyard.link:4444 --relay-key "sha256//yDfTGW7TXFszhqLmj0ByZKqgGTDCoqqVbaM6p/igVp0="
