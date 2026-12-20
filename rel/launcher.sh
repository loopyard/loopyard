#!/bin/sh
# Loopyard in one file: this script, then a compressed copy of the program
# (the Erlang runtime and Loopyard itself). The first run unpacks that copy
# among the user's program data; every run after starts from it at once.
# Each build unpacks to its own folder, so a runner started by an older build
# keeps what it is running from.
set -eu

id="@ID@"
dir="${XDG_DATA_HOME:-$HOME/.local/share}/loopyard"
root="$dir/$id"

if [ ! -f "$root/.unpacked" ]; then
  mkdir -p "$dir"
  tmp="$dir/.unpacking-$id-$$"
  rm -rf "$tmp"
  mkdir "$tmp"
  tail -n +@PAYLOAD_LINE@ "$0" | tar -xzf - -C "$tmp"
  : >"$tmp/.unpacked"
  # Whoever finishes first provides the copy. A second start that unpacked at
  # the same moment throws its own away.
  if [ -e "$root" ]; then rm -rf "$tmp"; else mv "$tmp" "$root" 2>/dev/null || rm -rf "$tmp"; fi

  # Copies left by earlier builds go, except one that something still runs
  # from (a runner outlives the server that started it, upgrades included).
  if command -v pgrep >/dev/null 2>&1; then
    for old in "$dir"/*/; do
      old="${old%/}"
      [ "$old" = "$root" ] && continue
      pgrep -f "$old/" >/dev/null 2>&1 || rm -rf "$old"
    done
  fi
fi

# The program names itself, so that the server can start its runner as
# `loopyard runner start`.
case "$0" in
  /*) LOOPYARD_EXE="$0" ;;
  */*) LOOPYARD_EXE="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")" ;;
  *) LOOPYARD_EXE="$(command -v "$0" || echo "$PWD/$0")" ;;
esac
export LOOPYARD_EXE
# A crash must not leave a dump in whatever folder the person happened to be in.
export ERL_CRASH_DUMP_SECONDS=0

# +Bd: Ctrl-C stops it, without the Erlang break menu. +fnu: file names are
# UTF-8 whatever the machine's locale says (a bare Linux box says none).
# standard_io_encoding: the same for what a program reads and writes, since
# without a locale (launchd starts the server with none) Erlang says Latin-1,
# and "·" went out as one byte that is not text and "🚀" as \x{1F680}, which
# is not JSON (2026-12-20: an agent's server restarted every five seconds).
# Code is loaded when it is first used, which starts a short command three
# times sooner than loading all of it up front.
exec "$root/erts-@ERTS@/bin/erl" -noshell +Bd +fnu -mode interactive \
  -kernel standard_io_encoding unicode \
  -boot "$root/releases/@VSN@/start" -boot_var RELEASE_LIB "$root/lib" \
  -config "$root/releases/@VSN@/sys" \
  -extra "$@"
exit 1
