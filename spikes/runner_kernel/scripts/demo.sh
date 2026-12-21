#!/bin/sh
# The upgrade/rollback state machine end to end, against a throwaway
# mothership. Needs: `mix run --no-start scripts/pack.exs /tmp/rk-ms/bundles`
# and `MIX_ENV=prod mix release` first. Everything lives in /tmp/rk-*.
. "$(dirname "$0")/env.sh"
K=/tmp/rk-k1
rm -rf $K $K.log; : > $MS/events.log; rm -f $MS/wanted $MS/ack
mothership_start || exit 1
ev() { wait_for $MS/events.log "$1" ${2:-180}; }

echo "== 1. first boot, nothing on disk; server offers demo-good"
want demo-good
kernel_start $K 15000
ev "status: %{\"bundle\" => \"$(cat $MS/bundles/demo-good)\", \"state\" => \"good\"}"
A1=$(cat $K/agent.pid); echo "agent (sleep) pid under demo-good: $A1"

echo "== 2. a bundle whose application cannot start: rolled back at once"
want demo-crash
ev '"state" => "rolled_back"'
grep -c "rolled_back" $MS/events.log

echo "== 3. offering the crashed one again: refused without fetching"
want demo-good; sleep 2; want demo-crash
ev '"state" => "refusing"'

echo "== 4. a bundle that starts but never reaches the server: the gate rolls it back"
want demo-silent
ev "\"from\" => \"$(cat $MS/bundles/demo-silent)\"" 240

echo "== 5. a second good build: switched in the same VM"
A2=$(cat $K/agent.pid)
want demo-good-2
ev "\"bundle\" => \"$(cat $MS/bundles/demo-good-2)\", \"state\" => \"good\""
A3=$(cat $K/agent.pid)
for p in $A1 $A2 $A3; do printf "agent pid %s alive: " $p; kill -0 $p 2>/dev/null && echo yes || echo no; done

echo "== 5b. the same bundle WITHOUT its consolidated protocols: how its struct prints"
want demo-good-noconsol
ev "\"bundle\" => \"$(cat $MS/bundles/demo-good-noconsol)\", \"state\" => \"good\""
grep "inspects its secret" $MS/events.log

echo "== 5c. a 16 MB bundle; the server dies mid-transfer and comes back"
want demo-big
ev "\"bundle\" => \"$(cat $MS/bundles/demo-big)\", \"state\" => \"fetching\""
sleep 1; mothership_stop; sleep 3; mothership_start
ev "\"bundle\" => \"$(cat $MS/bundles/demo-big)\", \"state\" => \"good\"" 300
grep -E "resuming|fetched" $K.log

echo "== 6. the server goes away; the kernel restarts; it runs its good bundle from disk"
mothership_stop
kernel_kill TERM
kernel_start $K 15000
wait_for $K.log "from disk" 180
grep "from disk" $K.log | tail -1

echo "== 7. killed (-9) during a trial: the next boot rolls back"
mothership_start
want real-runner
wait_for $K.log "trying bundle $(cut -c1-12 $MS/bundles/real-runner)" 240
kernel_kill KILL
kernel_start $K 15000
wait_for $K.log "the machine stopped during the trial" 240
ev "the machine stopped during the trial" 240

echo "== state on disk"; ls $K/bundles
mothership_stop; kernel_kill TERM
echo "== mothership events"; cat $MS/events.log
echo "== kernel log (warnings and infos)"; grep -E "kernel:|error" $K.log | tail -40
