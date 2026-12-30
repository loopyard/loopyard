#!/bin/sh
# Loopyard in one file: this script, then a compressed copy of the program
# (the Erlang runtime and Loopyard itself). The first run unpacks that copy
# among the user's program data; every run after starts from it at once.
# Each build unpacks to its own folder, so a runner started by an older build
# keeps what it is running from.
#
# On Linux the file is this script with the copy after it. On a Mac it is a
# signed native program carrying both (rel/macos/loopyard.c), which becomes
# this script, and says where in the file the copy is (LOOPYARD_PAYLOAD).
set -eu

id="@ID@"
dir="${XDG_DATA_HOME:-$HOME/.local/share}/loopyard"
root="$dir/$id"
payload="${LOOPYARD_PAYLOAD:-}"
unset LOOPYARD_PAYLOAD

# The program names itself, so that the server can start its runner as
# `loopyard runner start`. A program on trial (below) is named for the place
# it takes once it is good, which its trial is kept beside.
case "$0" in
  /*) LOOPYARD_EXE="$0" ;;
  */*) LOOPYARD_EXE="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")" ;;
  *) LOOPYARD_EXE="$(command -v "$0" || echo "$PWD/$0")" ;;
esac

# A runner's new program is tried here, by the program it replaces, and
# never by itself: whatever is wrong with the new one, this file is whole
# and has run on this machine (`LoopyardRunner.Upgrade`). The runner keeps
# the new one beside this file as `.next`, verified against the hash the
# server gave over its link, and writes `.trial` before it stops. Then:
#
#   .trial          ready: claimed (renamed to .trial.trying) and started,
#                   with a watch that ends it if the server has not
#                   acknowledged it in time
#   .trial.trying   started and gone before it was acknowledged (it
#                   crashed, it was killed, the Mac stopped): this program
#                   runs instead, and the new one is refused
#   .trial.expired  the watch ended it: the same
#   .trial.good     acknowledged: the new one takes this file's place (the
#                   new program does that itself; this finishes a switch cut
#                   short)
#
# Each step is one rename, so two starts, or a start and the watch, never
# both act on one trial. Only `runner start` looks.
trial() {
  t="$LOOPYARD_EXE.trial"

  if [ -f "$t.good" ]; then
    if [ -f "$LOOPYARD_EXE.next" ]; then
      ln -f "$LOOPYARD_EXE" "$LOOPYARD_EXE.previous" 2>/dev/null ||
        cp -p "$LOOPYARD_EXE" "$LOOPYARD_EXE.previous" || true
      if mv -f "$LOOPYARD_EXE.next" "$LOOPYARD_EXE"; then
        rm -f "$t.good"
        exec "$LOOPYARD_EXE" "$@"
      fi
    fi
    rm -f "$t.good"
  fi

  for how in trying expired; do
    if [ -f "$t.$how" ] && mv -f "$t.$how" "$LOOPYARD_EXE.refused" 2>/dev/null; then
      grep -q '^reason=' "$LOOPYARD_EXE.refused" ||
        printf 'reason=%s\n' "it stopped before the server acknowledged it" >>"$LOOPYARD_EXE.refused"
      rm -f "$LOOPYARD_EXE.next"
      echo "loopyard: the new program did not prove itself; this one runs instead" >&2
      return 0
    fi
  done

  [ -f "$t" ] || return 0
  if [ ! -f "$LOOPYARD_EXE.next" ]; then
    if mv -f "$t" "$LOOPYARD_EXE.refused" 2>/dev/null; then
      printf 'reason=%s\n' "the new program was not where it was put" >>"$LOOPYARD_EXE.refused"
    fi
    return 0
  fi
  mv -f "$t" "$t.trying" 2>/dev/null || return 0
  claim="$$.$(date +%s)"
  printf 'claim=%s\n' "$claim" >>"$t.trying"
  wait_s=$(sed -n 's/^deadline=\([0-9][0-9]*\)$/\1/p' "$t.trying" | head -n 1)
  wait_s=${wait_s:-180}
  pid=$$
  # The watch, let go of (started from a shell that ends at once), so that
  # it is no child of the program it watches, which would never reap it.
  (
    (
      sleep "$wait_s"
      if grep -qx "claim=$claim" "$t.trying" 2>/dev/null && mv "$t.trying" "$t.expired" 2>/dev/null; then
        # The new program may have said itself what it waited for.
        grep -q '^reason=' "$t.expired" ||
          printf 'reason=%s\n' "the server did not acknowledge it within $wait_s seconds" >>"$t.expired"
        kill -TERM "$pid" 2>/dev/null || exit 0
        sleep 20
        kill -KILL "$pid" 2>/dev/null || true
      fi
    ) </dev/null >/dev/null 2>&1 &
  )
  export LOOPYARD_EXE_AS="$LOOPYARD_EXE"
  exec "$LOOPYARD_EXE.next" "$@"
}

if [ -n "${LOOPYARD_EXE_AS:-}" ]; then
  LOOPYARD_EXE="$LOOPYARD_EXE_AS"
  unset LOOPYARD_EXE_AS
elif [ "${1:-}" = runner ] && [ "${2:-}" = start ]; then
  trial "$@"
fi

if [ ! -f "$root/.unpacked" ]; then
  mkdir -p "$dir"
  tmp="$dir/.unpacking-$id-$$"
  rm -rf "$tmp"
  mkdir "$tmp"
  if [ -n "$payload" ]; then
    tail -c "+$((${payload% *} + 1))" "$0" | head -c "${payload#* }" | tar -xzf - -C "$tmp"
  else
    tail -n +@PAYLOAD_LINE@ "$0" | tar -xzf - -C "$tmp"
  fi
  : >"$tmp/.unpacked"
  # Whoever finishes first provides the copy. A second start that unpacked at
  # the same moment throws its own away.
  if [ -e "$root" ]; then rm -rf "$tmp"; else mv "$tmp" "$root" 2>/dev/null || rm -rf "$tmp"; fi

  # Copies left by earlier builds stay until this one was called good: the
  # program takes them away then, all but a few (`LoopyardRunner.Programs`).
fi

export LOOPYARD_EXE
# Which build this is, as the server knows builds: the folder it unpacks to.
export LOOPYARD_BUILD="$id"
# A crash must not leave a dump in whatever folder the person happened to be in.
export ERL_CRASH_DUMP_SECONDS=0

# Each page, machine and agent is an open file or more, and what macOS
# starts at login may have 256 of them at first. Raised, never lowered.
files=$(ulimit -S -n)
if [ "$files" != unlimited ] && [ "$files" -lt 65536 ]; then
  ulimit -S -n 65536 2>/dev/null || ulimit -S -n "$(ulimit -H -n)" 2>/dev/null || true
fi

# +Bd: Ctrl-C stops it, without the Erlang break menu. +fnu: file names are
# UTF-8 whatever the machine's locale says (a bare Linux box says none).
# standard_io_encoding: the same for what a program reads and writes, since
# without a locale (launchd starts the server with none) Erlang says Latin-1,
# and "·" went out as one byte that is not text and "🚀" as \x{1F680}, which
# is not JSON (2026-12-20: an agent's server restarted every five seconds).
# Code is loaded when it is first used, which starts a short command three
# times sooner than loading all of it up front.
#
# The runner and what it starts run as the machine's kernel: the kernel's
# boot script loads only the runtime and the boot layer (`keel`,
# `loopyard_kernel`), never this program's own runner, and the boot layer
# runs the layers it holds: the server's, or the ones packed here
# (`LoopyardKernel`). Everything else is the whole program.
boot=start
kernel=""
case "${1:-} ${2:-}" in
  "runner start" | "runner acp" | "runner mcp" | "runner install-agent")
    boot=kernel
    kernel="-loopyard_kernel boot true"
    ;;
esac

# What stays in front of the runtime, where there is one: on a Mac, the
# program macOS knows as Loopyard (rel/macos/loopyard.c). On Linux the runtime
# itself; a unit file names it there.
front="$root/Loopyard.app/Contents/MacOS/Loopyard"
[ -x "$front" ] || front=""
# shellcheck disable=SC2086
exec ${front:+"$front"} "$root/erts-@ERTS@/bin/erl" -noshell +Bd +fnu -mode interactive \
  -kernel standard_io_encoding unicode $kernel \
  -boot "$root/releases/@VSN@/$boot" -boot_var RELEASE_LIB "$root/lib" \
  -config "$root/releases/@VSN@/sys" \
  -extra "$@"
exit 1
