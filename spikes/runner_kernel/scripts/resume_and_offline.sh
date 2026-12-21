#!/bin/sh
# A transfer cut in the middle goes on from where it was; then the kernel
# boots with no server at all and runs its good bundle from disk.
. "$(dirname "$0")/env.sh"
K=/tmp/rk-k2
rm -rf $K $K.log; : > $MS/events.log; rm -f $MS/wanted $MS/ack
export MS_PART_DELAY_MS=100
mothership_start || exit 1
want demo-big
kernel_start $K 15000
wait_for $MS/events.log '"state" => "fetching"' 180
sleep 2
echo "== cutting the connection: the server stops"; mothership_stop
ls -l $K/downloads
sleep 3; mothership_start
wait_for $MS/events.log "\"bundle\" => \"$(cat $MS/bundles/demo-big)\", \"state\" => \"good\"" 300
grep -E "resuming|fetched" $K.log

echo "== no server: stop it, stop the kernel, start the kernel"
mothership_stop; kernel_kill TERM
: > $K.log
kernel_start $K 15000
sleep 20
grep -E "from disk" $K.log
printf "listening mothership: "; lsof -nP -iTCP:5711 -sTCP:LISTEN | wc -l
cat $K/agent.pid | xargs ps -o pid=,command= -p
kernel_kill TERM
