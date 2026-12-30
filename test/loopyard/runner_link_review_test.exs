defmodule Loopyard.RunnerLinkReviewTest do
  # An adversarial review of the local runner link (`Loopyard.RunnerLink`,
  # Tether over a Unix socket) against the WebSocket path it replaced for
  # the local machine (`LoopyardWeb.RunnerSocket`, `Loopyard.Wire`). Every
  # test here is a way the two disagree, or the link fails, with real terms
  # and real processes; each is tagged :red while it fails. One runner link
  # per VM, so not async.
  use ExUnit.Case, async: false

  import Loopyard.Case, only: [eventually: 2, eventually: 3, link_status: 1]

  alias Loopyard.{Accounts, Agents, Machines, RunnerLink, Wire}
  alias Loopyard.Wire.Shapes

  setup do
    start_supervised!(RunnerLink)
    on_exit(fn -> RunnerLink.forget_turned_away() end)
    machine = Machines.local()
    # The local machine outlives every test, and a runner turned away here
    # would leave it "Needs updating" on the Machines page of later tests.
    on_exit(fn -> forget_turned_away(machine.id) end)

    link = [
      url: "http://127.0.0.1:1",
      socket: RunnerLink.path(),
      token: File.read!(Machines.local_token_file()),
      machine: machine.name
    ]

    {:ok, machine: machine, link: link}
  end

  # What `Machines` keeps of a runner turned away is cleared only when a
  # runner attaches, or the machine is removed, which the local one never is.
  # The table is the server's own, so it is cleared from inside it, after any
  # `turned_away` cast still in its mailbox.
  defp forget_turned_away(id) do
    :sys.replace_state(Machines, fn state ->
      :ets.delete(:loopyard_machines_live, {:turned_away, id})
      state
    end)
  end

  defp runner!(ctx) do
    start_supervised!({LoopyardRunner.Link, ctx.link})
    eventually(fn -> Machines.attached?(ctx.machine.id) end, "the local runner attached")
  end

  # Every call to `mfa` in this VM, to this test process, as `{:called, args}`.
  defp watch(mfa) do
    me = self()

    tracer =
      spawn_link(fn ->
        loop = fn loop ->
          receive do
            {:trace, _pid, :call, {_m, _f, args}} -> send(me, {:called, args})
            _ -> :ok
          end

          loop.(loop)
        end

        loop.(loop)
      end)

    :erlang.trace_pattern(mfa, true, [:local])
    :erlang.trace(:all, true, [:call, {:tracer, tracer}])

    on_exit(fn ->
      :erlang.trace(:all, false, [:call])
      :erlang.trace_pattern(mfa, false, [:local])
    end)
  end

  # A Tether client of the runner link that is not the runner: what an
  # outdated runner would be.
  defp dial(ctx) do
    {:ok, peer} =
      Tether.connect(
        transport: :local,
        path: RunnerLink.path(),
        secret: ctx.link[:token],
        protocol: Shapes.protocol(),
        versions: Shapes.versions(),
        handler: LoopyardRunner.Link.Handler,
        hello: %{machine: ctx.machine.name},
        max_frame_bytes: 67_108_864
      )

    Process.unlink(peer)
    ref = Tether.watch(peer)
    assert_receive {:tether, ^ref, :up}, 5_000
    on_exit(fn -> Process.exit(peer, :kill) end)
    peer
  end

  defp proc_id, do: "review-#{System.unique_integer([:positive])}"

  # Scenario: an agent's process ends having written more than 4,000 bytes
  # to stderr with any non-ASCII text in it (an emoji, a "✗", a path in
  # Japanese). The runner keeps the last 4,000 bytes (`Proc.stderr_tail/1`
  # cuts with `binary_part`), which can start inside a character. The
  # contract says `exited`'s tail is `{:string, max: 65_536}`, which must be
  # valid UTF-8, so the runner's `Tether.cast` is refused and only logged
  # ("could not send exited: {:invalid, {:bad_field, :tail}}").
  # Impact: the server never hears the process exited. The agent stays
  # where it was ("starting"/"working") with no error shown; every resume
  # replays the same refused `exited`; the runner holds the process for its
  # 60-minute linger. (Over the WebSocket it is not better: the term
  # arrives, and `Agents.Log.append/2` raises in `Jason.encode_to_iodata!`
  # on the invalid tail, crashing the agent's server. The root is the
  # runner's tail; the socket turns a crash into silence.)
  # Severity: HIGH.
  # Fix: cut the tail on a character boundary and
  # `String.replace_invalid/2` it in `Proc.stderr_tail/1`. Audit every
  # `@text`/`:string` the runner fills from bytes it did not make
  # (`start_failed`'s reason too).
  test "an agent whose process ends with a stderr tail starting mid-character is told", ctx do
    runner!(ctx)
    dir = Path.join(System.tmp_dir!(), "review-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    claude = Path.join(dir, "claude")

    # 2,001 "é" then "a": 4,003 bytes, so the last 4,000 start inside the second "é".
    File.write!(claude, ~S"""
    #!/bin/sh
    i=0; while [ $i -lt 2001 ]; do printf '\303\251' >&2; i=$((i+1)); done
    printf a >&2; exit 3
    """)

    File.chmod!(claude, 0o755)
    was = Application.get_env(:loopyard, :claude_cmd)
    Application.put_env(:loopyard, :claude_cmd, claude)
    on_exit(fn -> Application.put_env(:loopyard, :claude_cmd, was) end)

    {:ok, account} =
      Accounts.add(
        "r-#{System.unique_integer([:positive])}",
        "sk-ant-tok-r-" <> String.duplicate("x", 40)
      )

    {:ok, agent} =
      Agents.create(%{
        "folder" => System.tmp_dir!(),
        "machine_id" => ctx.machine.id,
        "account_id" => account.id
      })

    on_exit(fn -> Agents.archive(agent.id) end)
    :ok = Agents.send_message(agent.id, "hello")

    eventually(
      fn -> Enum.any?(Agents.view(agent.id).items, &(&1[:text] =~ "(exit 3)")) end,
      # Seen to fail once in a full run (2026-12-30), and never again since:
      # the next time, it says what the agent and its machine were at.
      fn ->
        view = Agents.view(agent.id)

        "the agent saying Claude stopped (exit 3), with #{inspect(view.status)}, " <>
          "#{inspect(Enum.map(view.items, &{&1.kind, &1[:text]}))}, " <>
          "attached: #{Machines.attached?(ctx.machine.id)},"
      end,
      600
    )
  end

  # Scenario: a runner from an older Loopyard (it outlives the server on
  # purpose, `Loopyard.LocalRunner`) dials the new server's socket. Its
  # contract is unchanged (a Wire version bump is a change of meaning, not
  # always of shape), so Tether shares everything. Over the WebSocket a
  # `hello` with another `wire` is answered `unwelcome`, the Machines page
  # says so, and `LocalRunner.outdated/1` replaces the runner at once.
  # `RunnerLink.arrived/2` ignores `wire` and attaches it.
  # Impact: an outdated local runner is attached and kept: it is never
  # replaced (LocalRunner only replaces runners that are not attached) and
  # both sides act on terms whose meaning moved.
  # Severity: MEDIUM.
  # Fix: check `wire == Wire.version()` in `arrived({:hello, ...})` as
  # `RunnerSocket` does (cast `unwelcome`, `turned_away`, `outdated`,
  # close); and pin the version in the contract
  # (`use Tether.Contract, pins: [wire: 3]`) so a bump refuses at the
  # handshake.
  test "a runner speaking another wire version is turned away, as over the WebSocket", ctx do
    peer = dial(ctx)
    old = Wire.version() - 1
    assert :ok = Tether.cast(peer, {:hello, ctx.machine.name, old, [], %{}})
    Process.sleep(500)
    refute Machines.attached?(ctx.machine.id), "an outdated runner was attached"
  end

  # Scenario: the runner's contract and the server's diverge (a runner
  # built from another checkout, or one left over from before a change to
  # one message). Tether shares only what both describe alike, so the
  # runner's `output` is `{:error, :not_shared}` at the runner and never
  # leaves; `hello` is still shared, so the server attaches it.
  # Impact: the machine shows online and agents are started on it, but
  # nothing they print ever arrives (the runner only logs a warning per
  # line). The agent hangs; nothing on the Machines page says why; the
  # runner is never replaced because it is attached.
  # Severity: MEDIUM.
  # Fix: on hello, check `Tether.info(peer).shared` is `:all` (or holds
  # every message the runner must send); if not, treat it as an outdated
  # runner (turned_away + LocalRunner.outdated + close).
  #
  # Since Tether's revision 5 there are no contracts to compare: a
  # message that changes shape moves `Loopyard.Wire.Shapes.versions/0`,
  # and Tether refuses a runner that shares no version with this server
  # before it is let in. One that does share it is held to the server's
  # shapes: a message in another shape is not understood, and dropped.
  test "a runner whose messages have diverged is not attached", ctx do
    {:ok, peer} =
      Tether.connect(
        transport: :local,
        path: RunnerLink.path(),
        secret: ctx.link[:token],
        protocol: Shapes.protocol(),
        # `output` carries a field more, so its version moved.
        versions: [Enum.max(Shapes.versions()) + 1],
        handler: LoopyardRunner.Link.Handler,
        hello: %{machine: ctx.machine.name},
        max_frame_bytes: Shapes.max_frame_bytes()
      )

    Process.unlink(peer)
    on_exit(fn -> Process.exit(peer, :kill) end)

    eventually(
      fn -> match?({:ok, %{dial_error: {:no_common_version, _, _}}}, Tether.info(peer)) end,
      "the runner refused for its version"
    )

    assert {:error, :disconnected} = Tether.cast(peer, {:output, "p", 1, "x", 0})

    assert {:error, :disconnected} =
             Tether.cast(peer, {:hello, ctx.machine.name, Wire.version(), [], %{}})

    Process.sleep(500)

    refute Machines.attached?(ctx.machine.id),
           "attached a runner that cannot send output to this server"
  end

  # Scenario: a client of the socket sends messages before (or without)
  # `hello`. `RunnerSocket` ignores everything from a runner that has not
  # said hello (`attached: false`); `RunnerLink.arrived/2` delivers them at
  # once under the machine's id.
  # Impact: a runner that is not attached (refused, or never said hello)
  # still has its output, proposals and port registrations acted on; with
  # the version check above added, an outdated runner would still be heard.
  # Needs the secret, so it is a robustness gap, not a way in.
  # Severity: LOW.
  # Fix: keep `attached?` in `peer.assigns` (Tether assigns, or a
  # process-dictionary flag in the inbox) and drop terms until hello attached.
  test "nothing from a runner that has not said hello is acted on", ctx do
    watch({RunnerLink, :deliver, 2})
    peer = dial(ctx)
    assert :ok = Tether.cast(peer, {:vitals, %{"load" => 1}})
    assert :ok = Tether.cast(peer, {:gone, "p"})
    refute_receive {:called, ["local", _]}, 1_000
  end

  # Scenario: a person sends an agent a message with two PDFs of 13 MB
  # (each under `Attachments` @pdf_max of 20 MB, so both go inline, base64):
  # one stdin line of about 35 MB. The WebSocket takes it (frames up to
  # 96 MB; `Wire.from_mothership?` has no size limit on `data`); the
  # contract caps `input`'s data at 32 MB, so the bridge's `Tether.cast`
  # is refused and only logged, and `Machines.send_to/2` has already said
  # `:ok`.
  # Impact: the message never reaches Claude and nobody is told. It stays
  # "flying"; every reattach resends it and it is refused again. The agent
  # waits forever. (Over the WebSocket Claude would at least answer with
  # an error the person sees.)
  # Severity: MEDIUM.
  # Fix: one limit for both links: raise `@line` to what the attachments
  # can make (and `max_frame` with it), or cap inline attachments per
  # message below 32 MB in `Attachments.fit`; and have the bridge tell the
  # agent when a cast is refused rather than only logging.
  test "a message with attachments of 35 MB reaches the runner, as over the WebSocket", ctx do
    runner!(ctx)
    watch({LoopyardRunner.Link, :arrived, 2})
    proc = proc_id()
    line = :binary.copy("A", 35_000_000)
    assert :ok = Machines.send_to("local", {:input, proc, 1, line})
    # Tens of megabytes: slow on a busy machine.
    assert_receive {:called, [{:input, ^proc, 1, _}, _]}, 45_000
  end

  # Scenario: a process prints one line of 40 MB (stream-json with a large
  # tool result or picture). The runner keeps lines up to 48 MB
  # (`Proc` @max_line) and replaces longer ones with a `line_dropped`
  # marker; the WebSocket carries 96 MB frames. The contract caps `line`
  # at 32 MB, so lines between 32 and 48 MB are refused at the runner and
  # logged: neither the line nor the marker arrives.
  # Impact: a silent gap in the agent's output (seen only as a jump in
  # seq); whatever that line was (a result, the turn's end) is lost.
  # Severity: LOW.
  # Fix: make the runner's @max_line and the contract's @line the same
  # number (and below max_frame with room for the envelope).
  test "a 40 MB line is delivered or replaced by the marker, never lost", ctx do
    runner!(ctx)
    watch({RunnerLink, :deliver, 2})
    proc = proc_id()
    # What `Proc` emits for a line under its @max_line of 48 MB.
    line = :binary.copy("a", 40_000_000)
    LoopyardRunner.Link.push({:output, proc, 1, line})
    # Tens of megabytes: slow on a busy machine.
    assert_receive {:called, ["local", {:output, ^proc, 1, _line}]}, 45_000
  end

  # Scenario: the local token file is gone or empty while the machine
  # record still exists (a home restored from a backup without it, a
  # cleanup, a disk error mid-write). `RunnerLink.start_link/0` does
  # `File.read!` and hands the result to Tether, which raises for a
  # secret under 32 bytes. RunnerLink is a child of the application
  # supervisor, so the whole server fails to boot. Before, only the local
  # runner failed (it could not read --token-file) and the server ran.
  # `Machines.rejoin("local")` refuses, so there is no way back from the UI.
  # Impact: Loopyard does not start at all.
  # Severity: MEDIUM.
  # Fix: when the file is missing or short, give the local machine a new
  # token (as `Machines.local/0` does for a new one) and write the file,
  # or start without the listener and say why, rather than crash.
  test "a missing local token file does not stop the link from starting", ctx do
    file = Machines.local_token_file()
    token = ctx.link[:token]
    on_exit(fn -> Loopyard.write_private!(file, token) end)
    stop_supervised!(RunnerLink)
    File.rm!(file)
    assert {:ok, _} = start_supervised(RunnerLink)
  end

  test "an empty local token file does not stop the link from starting", ctx do
    file = Machines.local_token_file()
    token = ctx.link[:token]
    on_exit(fn -> Loopyard.write_private!(file, token) end)
    stop_supervised!(RunnerLink)
    Loopyard.write_private!(file, "")
    assert {:ok, _} = start_supervised(RunnerLink)
  end

  # Scenario: Loopyard started with a `--home` whose path is longer than
  # about 87 bytes (a home inside a project or worktree, a long user name,
  # macOS's /var/folders temp dirs plus a name). The socket is
  # `<home>/link/runner.sock`, and a Unix socket path is limited to 104
  # bytes on macOS (108 on Linux): `listen` fails with `:einval`, so
  # RunnerLink, a child of the application supervisor, fails and the
  # server does not boot. The WebSocket it replaced had no such limit.
  # Impact: Loopyard does not start at all for such a home; the error
  # (`:einval`) does not say why.
  # Severity: LOW.
  # Fix: keep the socket at a short path that does not depend on the home
  # (a 0700 folder under /tmp or $XDG_RUNTIME_DIR named by a hash of the
  # home), or check the length and say so.
  test "a home with a long path does not stop the link from starting", ctx do
    home = Loopyard.home()
    on_exit(fn -> Application.put_env(:loopyard, :home, home) end)
    stop_supervised!(RunnerLink)
    long = Path.join(System.tmp_dir!(), "a-home-inside-a-project-#{String.duplicate("x", 80)}")
    File.mkdir_p!(Path.join(long, "machines"))
    Loopyard.write_private!(Path.join(long, "machines/local.token"), ctx.link[:token])
    on_exit(fn -> File.rm_rf!(long) end)
    Application.put_env(:loopyard, :home, long)
    assert byte_size(Loopyard.path(["link", "runner.sock"])) > 104
    # The socket goes where its path fits, in a folder of this user's own.
    assert byte_size(RunnerLink.path()) <= 103
    assert {:ok, _} = start_supervised(RunnerLink)
    assert RunnerLink.listening?()
    assert %File.Stat{mode: mode} = File.stat!(Path.dirname(RunnerLink.path()))
    assert Bitwise.band(mode, 0o777) == 0o700
  end

  # Scenario: another client connects with the token while the runner is
  # attached (a second runner started by hand with --socket, or a second
  # one launched while the first was thought gone). Tether replaces the
  # older connection and tells it `:replaced`, after which that client
  # never dials again. `LoopyardRunner.Link` ignores `:replaced` (only
  # `:down` is handled): it keeps `up: true`, says it is up, and logs a
  # failed send per line. When the other client goes, the real runner
  # never comes back by itself; only `LocalRunner` killing it after 60 s
  # (taking its agents' processes with it) does. Over the WebSocket the
  # replaced runner kept retrying and came back.
  # Severity: LOW.
  # Fix: handle `{:tether, peer, :replaced}` in the runner's Link: mark it
  # down, and dial again later (a fresh Tether.connect, with backoff), as
  # the WebSocket path does.
  test "a runner whose connection was replaced comes back when the other goes", ctx do
    runner!(ctx)
    runner_peer = :sys.get_state(LoopyardRunner.Link).peer
    other = dial(ctx)
    eventually(fn -> link_status(runner_peer) == :replaced end, "the runner replaced")
    Process.exit(other, :kill)

    eventually(
      fn -> link_status(:sys.get_state(LoopyardRunner.Link).peer) == :up end,
      "the runner connected again",
      800
    )

    eventually(fn -> Machines.attached?(ctx.machine.id) end, "the machine back")
  end
end
