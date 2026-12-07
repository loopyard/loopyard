#!/bin/sh
# Every start is a fresh demo: whatever visitors did is gone when the machine
# stops, which it does when nobody is using it.
set -e
D=/root/loopyard-demo
rm -rf "$D"
python3 /opt/demo/seed.py "$D"
cd "$D/home"
export HOME="$D/home" PATH="/opt/demo:$PATH"
exec loopyard server start --home "$D/state" --port 8080 --lan --url https://loopyard-demo.fly.dev --ports 4200-4219 --path "$D/home"
