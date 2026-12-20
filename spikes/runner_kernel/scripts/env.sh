# Sourced by the experiment scripts. Throwaway homes in /tmp, ports 5711/5712.
export PATH=$(echo $PATH | tr ':' '\n' | grep -v ".local/share/loopyard" | paste -sd: -)
export LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8
SPIKE=$(cd "$(dirname "$0")/.." && pwd)
MS=/tmp/rk-ms
KERNEL="$SPIKE/_build/prod/rel/ly_kernel/bin/ly_kernel"

mothership_start() {
  (cd "$SPIKE" && MS_HOME=$MS MS_PORT=5711 nohup mix run --no-halt -e 'LyKernel.Dev.Mothership.main()' >>$MS/out.log 2>&1 & echo $! > $MS/pid)
  for i in $(seq 1 240); do grep -q listening $MS/out.log 2>/dev/null && return 0; sleep 1; done
  echo "mothership did not start"; return 1
}
mothership_stop() { pkill -f "LyKernel.Dev.Mothership.main" || true; sleep 1; }

# kernel_start HOME [GATE_MS]
kernel_start() {
  LYK_HOME=$1 LYK_SERVER=127.0.0.1:5711 LYK_PIN=$(cat $MS/pin) LYK_MACHINE=spike-mac \
    LYK_GATE_MS=${2:-15000} RELEASE_DISTRIBUTION=none ERL_CRASH_DUMP_SECONDS=0 \
    nohup "$KERNEL" start >>$1.log 2>&1 &
  echo $! > $1.pid
}
kernel_kill() { pkill -${1:-TERM} -f "rel/ly_kernel" || true; sleep 2; }
want() { cat $MS/bundles/$1 > $MS/wanted; echo "== offering $1 ($(cut -c1-12 $MS/wanted))"; }
wait_for() { for i in $(seq 1 ${3:-120}); do grep -q "$2" "$1" 2>/dev/null && return 0; sleep 1; done; echo "TIMEOUT waiting for '$2' in $1"; return 1; }
