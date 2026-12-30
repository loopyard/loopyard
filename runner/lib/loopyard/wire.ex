defmodule Loopyard.Wire do
  @moduledoc """
  Everything a mothership and a runner say to each other.

  Messages are plain Elixir terms, each a Tether message, over whichever
  link a runner came by (`Loopyard.RunnerLink`). This module is the whole
  vocabulary; `Loopyard.Wire.Shapes` bounds every field, and each side's
  handler takes only what is listed here, so neither side can be made to
  act on a shape it does not know.

  Mothership to runner:

    * `{:start, proc, spec}` — run `spec.cmd` with `spec.args` in `spec.cwd`
      with `spec.env` (on top of a clean base environment)
    * `{:input, proc, n, data}` — line `n` for the process's stdin. The
      mothership numbers them from 1 and may send one more than once; the
      runner writes each number once, in order
    * `{:stop, proc}` — end the process and everything it started
    * `{:sign_in, kind, account, auth}`: the account's sign-in as the server
      has it now (`LoopyardRunner.CodexSignIn`), nil when nothing here runs
      on it, `:forget` once what was here was handed over
    * `{:bad_version, program, version, bad}` — that version of a coding
      agent did not start on this machine (`true`): the runner passes over
      it (`LoopyardRunner.Tools.mark/3`) until a newer one comes; `false`
      takes that back. Answered with `tools`
    * `{:harness, versions}` — the version of each coding agent every
      machine runs, named by the mothership (a map of program, or "node",
      to version): the runner keeps it, fetches exactly those it lacks with
      each tool's installer (`LoopyardRunner.Tools.follow/1`, `catch_up/1`)
      and stops looking for releases by itself while it is said. Said to a
      runner whose tools report says "follows", as it attaches and when the
      versions change. Answered with `tools`
    * `{:ack, proc, seq}` — output up to `seq` is stored; the runner may drop it
    * `{:resume, proc, seq}` — send again everything after `seq`
    * `{:peek, proc, ref, path}` — the end of the file a background command
      of that process writes its output to. The runner decides whether it is
      such a file (`LoopyardRunner.Peek`); `ref` comes back with the answer
    * `{:unwelcome, wire}` — said instead of anything else to a runner whose
      `hello` named another vocabulary version than the mothership's `wire`,
      just before the link is closed. Adding it changed nothing for a runner
      that is welcome, so the version did not move
    * `{:port_ready, proc, port, urls}` — Loopyard serves the port that
      process registered at these addresses
    * `{:port_refused, proc, port, reason}` — and this one it will not serve

    * `{:files, owner}` — make the folder this machine keeps `owner`'s
      attached files in (`LoopyardRunner.Files`), so a program can be
      pointed at it before it holds anything
    * `{:file, owner, name, bytes}` — keep a file a person attached under
      that name in that folder. May be said more than once
    * `{:unfile, owner, name}` — remove it; with `nil` for the name, all of
      that owner's files
    * `{:proposed, proc, ref, {:ok | :error, text}}` — the answer to that
      process's `propose`: words for the Claude that asked
    * `{:refused, :needs_remote_access}` — said instead of anything else to
      a runner that came through the relay while this server's remote
      access is not paid for, just before the link is closed; it links
      directly, for free
    * `{:removed, server}` — an owner removed this machine; `server` is
      what this Loopyard is called. Said instead of anything else just
      before the link is closed: the runner says so, forgets its key and
      stops, rather than asking again at a door that will not open
    * `{:relay_at, address}` — where this server is reached through the
      relay (`"host:port"`), for the runner to fall back to when it cannot
      reach it directly; nil when it uses no relay. Said to a runner on
      another machine as it attaches, and again whenever it changes
    * `{:link_at, addresses}` — every address this server's machine link
      can be reached at directly now (`["host:port", ...]`, at most 16):
      the addresses it listens at, best first. The runner keeps them beside
      the one it joined with and dials each in turn (`LoopyardRunner.LinkAt`),
      so it finds the server again when its address changes. Hints only:
      what answers is held to the server's key. Said to a runner on another
      machine as it attaches, and again whenever they change; not said
      while there are none
    * `{:set_login, on}` — an owner turned starting at login on (`true`) or
      off on this machine's page: the runner enables or disables its
      launchd agent (`LoopyardRunner.Login`), keeps running either way,
      and answers with `login`
    * `{:set_awake, on}` — whether this machine is kept awake while its
      runner runs (`LoopyardRunner.Awake`): said as a runner that offers
      it (its "awake" service) attaches, and again when an owner turns it
      on (`true`) or off on its page. Unanswered: the "services" fact
      already says whether it can
    * `{:run_build, build, sha, size, how}` — this server runs `build`,
      another than the one the runner said in its hello ("build"): its
      program for that machine ("program") is `size` bytes with this
      SHA-256. The runner takes it over the link (`build_part`), tries it
      and goes back by itself if it does not prove itself
      (`LoopyardRunner.Upgrade`). `how` is `:idle` (switch once no process
      runs there), `:now` (an owner pressed Update now: switch, stopping
      them) or `:retry` (an owner pressed Try again: forget that this build
      was refused there). Said as it attaches, and when an owner asks
    * `{:restart, build, how}` — to the runner the server starts on its own
      machine (one whose hello says "restarts"): the server's program is now
      `build`. The runner stops once every process is held by a keeper and
      none waits on an answer (`:idle`), or at once (`:now`), saying where it
      stands as `update` ("waiting" with "agents" no keeper holds and
      "asking" answers waited for, then "switching"); the server then starts
      the new program, whose runner takes the processes back. Added without
      moving the version: a runner from before drops it, and the server
      replaces that one only while it runs nothing
    * `{:build_good, build}` — a runner on trial with `build` attached:
      it is good, and becomes the program
    * `{:pack, ref, op, params}` — a question about carrying a folder to
      or from this machine (`LoopyardRunner.Pack.ask/2`), `params` a plain
      map: `"measure"` (what an agent's start folder holds, project by
      project, and how big each is), `"room"` (whether there is a free
      place and room for what would arrive, and how much is here of a move
      already), `"place"` (put every part of a move in place, together),
      `"discard"` (take away everything a move has here: it is not going
      on), `"settle"` (a move finished: forget what it placed), and of the
      folder a move left: `"source"` (why it stays, if it does),
      `"source_remove"` (take it away, looked at once more),
      `"source_there"` (which folders are here: asked of the machine it
      went on to, first) and `"source_forget"`. Answered with `packed`. Said only to a runner whose "services" fact has
      `"pack"` as `"listed"`

  Runner to mothership:

    * `{:hello, machine, wire, procs, facts}` — which machine this is, the
      vocabulary version it speaks, what it is running (`{proc, seq, os_pid}`
      per process) and what is installed (a map with string keys). Among
      the facts, "roots" lists the folders it may start processes in; a
      runner from before that was added leaves it out
    * `{:started, proc, os_pid}` / `{:start_failed, proc, reason}`
    * `{:tools, report}` — what it has of each coding agent now (a plain
      map, the same as the "versions", "bad" and "checked" of its "acp"
      fact): said after a daily look for a newer release, an install, or
      `bad_version`
    * `{:installing, proc, line}` — the coding agent that process runs is
      not on this machine, so the runner installs it first with the tool's
      own installer (`LoopyardRunner.Tools`): said in place of `started`,
      then once per line the installer says; `started` (or `start_failed`)
      follows when it is done. Input that arrives meanwhile is held and
      written once the program runs. Added without moving the version: a
      mothership from before drops it unread and simply hears `started`
      later; a runner from before answers `start_failed` as it always did
    * `{:output, proc, seq, line}` — one line the process printed, untouched
    * `{:taken, proc, n}` — input up to line `n` has been written to the
      process; the mothership may stop keeping it
    * `{:exited, proc, seq, status, stderr_tail}` — the process ended; numbered
      in the same sequence as its output so it replays like a line
    * `{:gone, proc}` — the runner has no such process
    * `{:peeked, proc, ref, tail}` — the answer to `peek`: the file's last
      part as text, or nil if it may not or cannot be read
    * `{:vitals, report}` — a short health report (a map with string keys)
    * `{:ports, rows}` — every port its processes have registered
      (`{proc, port, info}` each), said once after `hello`
    * `{:port_opened, proc, port, info}` / `{:port_closed, proc, port}` — a
      process registered a port it serves, or no longer does. `info` is a
      plain map: "name", and "pid" and "command" of what listens there
    * `{:propose, proc, ref, request}` — that process's Claude asks through
      its Loopyard tools for something only the person may allow, or wants
      to know what it may ask for (`Loopyard.Actions`). `request` is a plain
      map. Said again after every `hello` until it is answered, so the same
      `ref` may come more than once

    * `{:packed, ref, answer}` — the answer to `pack` (a plain map with
      `"ok"`), or, for the `ref` a pack stream was opened with, how far
      packing has got (`%{"progress" => %{"files", "bytes"}}`)

    * `{:login, report}` — whether it starts at login now, as launchd says
      it (a plain map, the same as the "login" fact in `hello`): the answer
      to `set_login`
    * `{:update, report}` — where taking the server's build stands (a plain
      map, the same as the "update" fact in `hello`): "state" is "taking"
      ("done" and "size" bytes), "waiting" ("agents" running), "switching",
      "ready" (started by hand: tried at its next start), "trying" (this
      is the new build, not yet acknowledged) or "failed" ("from", the
      build it is on, and "reason"; "went_back" when it was tried); an
      empty map when there is nothing to say

  A call, runner to mothership:

    * `{:build_part, sha, n}` — part `n` (from 0) of the build with that
      hash, `LoopyardRunner.Upgrade.part_bytes/0` long but the last:
      answered `{:ok, bytes}`, or `{:error, :unknown_build}` when this
      server has no such build now. Pulled one at a time, so a transfer
      holds one part in memory at each end and other messages go between
      the parts

  A stream (`Tether.Stream`), mothership to runner, on the same link:

    * `{:port, proc, port}` — someone connected to Loopyard's port for that
      process's `port`: the runner connects to it on this machine's
      loopback and carries the connection's bytes both ways on the stream
      (`LoopyardRunner.Forward`), each direction ending by itself. It
      accepts only a port that process registered, and refuses with
      `:not_open`, `:busy` (that port's share of connections is taken) or
      `:closed` (nothing answers there). The runner opens no streams, and
      the mothership's handler takes none.

    * `{:service, name, id, params}` — a person at the server opened a
      service of this machine's (`LoopyardRunner.Abilities`): `"shell"`
      with `%{rows:, cols:}`, a login shell on a pty whose bytes are the
      stream's (`LoopyardRunner.Shell`). Refused `:refused` when the
      machine was started without it (`--no-shell`), `:unsupported` when
      its system has no way of doing it, `:busy` past 16. The shell
      exiting resets the stream `{:exited, status}`; the stream ending
      any other way hangs the shell up.

    * `{:service, "pack", id, %{"do" => "pack" | "unpack", "unit" => unit}}`
      — a folder of this machine's as a compressed stream of bytes, or
      such a stream written into a folder (`LoopyardRunner.Pack`,
      `LoopyardRunner.Pack.Format`). `unit` names what: `"folder"` and
      `"loose"` with a `"path"` inside the folders agents may start in,
      `"session"` (a coding agent's record of a session, which the
      runner finds itself) or `"files"` (an owner's attached files).
      Unpacking also names the `"move"` and the `"part"` of it, the same for
      each try, which is how what arrived before is found again; `id` is of
      this try alone. Packing, the runner writes the list of what there is,
      reads one line of JSON (what the other machine has of it), writes the
      rest and closes; unpacking, it writes that line after the list, then
      one for each step (`"at"`: `"looking"`, `"unpacking"`, `"checking"`)
      and a last one with `"ok"`, and closes. Refused `:outside`, `:missing`,
      `:exists` (unpacking over a folder that holds something),
      `:unsupported` or `:not_understood`. The mothership carries one into
      the other; a runner never opens a stream to another runner.

  A cast, mothership to runner, for an open service:

    * `{:resize, id, rows, cols}` — that shell's terminal is now this size

  The service stream and `resize` were added without moving the version
  too: a runner from before them refuses the stream as not understood,
  which the server says as the machine needing its update.

  `harness` was added without moving the version: a runner from before
  it says no "follows" and is sent none (the mothership fetches for it by
  starting `install-agent NAME@VERSION` and starts its agents on the named
  version all the same); an older mothership sends none, so a newer
  runner keeps up by itself, as before, three days after one last led it.

  `installing`, `tools` and `bad_version` were added without moving the
  version either: each end drops what it does not know, so an older
  runner simply never marks a version bad (the mothership then holds
  agents back across machines instead), and an older mothership hears
  what a machine has at its next hello.

  The port messages were added without moving the version: a runner from
  before them never sends them and drops them unread (they are not in its
  vocabulary), so it keeps working and its processes simply have no ports.

  A port's connections went as messages (`tcp_open`, `tcp_data`, `tcp_ack`,
  `tcp_close`) until Tether had streams; they went without moving the
  version either. A runner from then is still let in, so it can take the
  server's build over the link (`run_build`), and its agents run as
  before; only its ports are not carried: its Tether speaks revision 5,
  which has no streams, so opening one is `{:error, :unsupported}`
  without a byte sent, and the door tells the visitor the machine needs
  its update (`Loopyard.Ports`). Moving the version would turn every
  joined machine away at once instead.

  `pack`, `packed` and the `"pack"` service were added without moving the
  version too: a runner from before them names no `"pack"` among its
  services, and the server offers no move to or from its machine. So it was
  when the pack came to begin with a list: the service is `"listed"` since,
  where it was `"available"`, and each side takes the other word as a
  machine that needs its update.

  The file messages were added the same way, and so were `propose`,
  `proposed`, `relay_at`, `link_at`, `refused` and `removed` (a runner from before
  it is told nothing, and is let go as before), and `set_login` and
  `login`: a runner from before them says no "login" fact, and the server
  sends it no `set_login` (its page says the setting comes with an update);
  an older server never sends one, so a newer runner never answers.
  `set_awake` the same way: a runner from before it says no "awake"
  service and is sent none; an older server sends none, and a newer runner
  keeps its machine awake, as by default. A runner that keeps files
  says where in its facts ("files"), and the mothership sends none to a
  runner that does not.

  The build messages were added the same way: a runner from before them
  says no "build" in its hello, and is sent none (it is still brought up
  to date by `unwelcome` when the version moves); an older server sends
  none, so a newer runner stays on its build.

  `proc` is an id the mothership chooses. The runner never looks inside
  `data` or `line`.
  """

  @version 3

  @doc "The vocabulary version; a runner reports it in `hello`."
  def version, do: @version
end
