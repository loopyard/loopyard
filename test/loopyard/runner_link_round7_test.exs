defmodule Loopyard.RunnerLinkRound7Test do
  # Round 7 of the adversarial review of the local runner link
  # (`Loopyard.RunnerLink`), against the fixes in a623eef6. Each test is a
  # way the link still fails, with real terms and real processes, tagged
  # :red while it fails. One runner link per VM, so not async.
  use ExUnit.Case, async: false

  import Loopyard.Case, only: [eventually: 2]

  alias Loopyard.{Machines, RunnerLink, Wire}

  # A runner's contract where everything it SENDS is as this server has it,
  # and one thing it is SENT (`start`) has changed shape: a runner built
  # from a checkout where `start`'s spec gained a field, Wire version
  # unchanged.
  defmodule StartDivergedContract do
    use Hermetic.Contract, name: "Loopyard.Wire.Contract"

    @proc {:string, max: 256}
    @text {:string, max: 65_536}
    @path {:string, max: 4_096}

    hello([machine: {:string, max: 256}], from: :client)

    # Was `spec: {:map, [cmd:, args:, cwd:, env:]}`; now one field more.
    cast(
      :start,
      [
        proc: @proc,
        spec:
          {:map,
           [
             cmd: @path,
             args: {:list, @text, max: 10_000},
             cwd: @path,
             env: {:map_of, {:string, max: 1_024}, {:string, max: 1_048_576}, max: 10_000},
             shell: :boolean
           ]}
      ],
      from: :server
    )

    cast(:stop, [proc: @proc], from: :server)

    cast(
      :hello,
      [
        machine: {:string, max: 256},
        wire: :integer,
        procs: {:list, {:tuple, [@proc, :integer, :integer]}, max: 10_000},
        facts: :plain
      ],
      from: :client
    )

    cast(:started, [proc: @proc, os_pid: :integer], from: :client)
    cast(:start_failed, [proc: @proc, reason: @text], from: :client)
    cast(:output, [proc: @proc, seq: :integer, line: {:binary, max: 96_000_000}], from: :client)
    cast(:taken, [proc: @proc, n: {:integer, min: 0}], from: :client)

    cast(:exited, [proc: @proc, seq: :integer, status: :integer, tail: @text], from: :client)

    cast(:gone, [proc: @proc], from: :client)
  end

  defmodule StartDivergedRouter do
    use Hermetic.Router,
      contract: Loopyard.RunnerLinkRound7Test.StartDivergedContract,
      role: :client

    cast(:start, __MODULE__, :start)
    cast(:stop, __MODULE__, :stop)
    def start(_proc, _spec), do: :ok
    def stop(_proc), do: :ok
  end

  setup do
    start_supervised!(RunnerLink)
    on_exit(fn -> RunnerLink.forget_turned_away() end)
    machine = Machines.local()
    # The local machine outlives every test: a runner turned away here would
    # leave it "Needs updating" on the Machines page of later tests.
    on_exit(fn ->
      :sys.replace_state(Machines, fn state ->
        :ets.delete(:loopyard_machines_live, {:turned_away, machine.id})
        state
      end)
    end)

    link = [
      url: "http://127.0.0.1:1",
      socket: RunnerLink.path(),
      token: File.read!(Machines.local_token_file()),
      machine: machine.name
    ]

    {:ok, machine: machine, link: link}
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

  defp drain(count \\ 0) do
    receive do
      {:called, _} -> drain(count + 1)
    after
      0 -> count
    end
  end

  # Scenario: a runner whose contract differs from this server's only in a
  # message the SERVER sends (`start` here; `input`, `stop`, `ack`,
  # `resume` alike), with the same Wire version. `RunnerLink.speaks?/1`
  # checks only that the runner can send `started start_failed output
  # taken exited gone` (`@needed`), so the hello is welcomed and the
  # machine attached. Every `start` the server sends then goes through the
  # bridge's `Hermetic.cast`, is `{:error, :not_shared}`, and is only
  # logged; `Machines.send_to/2` has already said `:ok`.
  # Impact: the machine shows online; every agent started on it sits in
  # "starting" forever with no error (input/stop/resume diverging: messages
  # never written, stops never done, output never resumed). Nothing turns
  # the runner away or replaces it (LocalRunner only replaces unattached or
  # outdated runners). The same silent failure round 6 fixed for the
  # runner's side, left open for the server's.
  # Severity: MEDIUM.
  # Fix: make `@needed` cover both directions (at least start, input,
  # stop, ack, resume, files/file, unwelcome), or simply require
  # `shared: :all` (the local runner is always built from the same
  # Loopyard as this server; any divergence means it is outdated).

  test "a runner that cannot be sent start is not attached", ctx do
    {:ok, peer} =
      Hermetic.connect(
        transport: :local,
        path: RunnerLink.path(),
        secret: ctx.link[:token],
        contract: StartDivergedContract,
        router: StartDivergedRouter,
        hello: %{machine: ctx.machine.name},
        max_frame: 100_663_296
      )

    Process.unlink(peer)
    :ok = Hermetic.monitor(peer)
    assert_receive {:hermetic, ^peer, :up}, 5_000
    on_exit(fn -> Process.exit(peer, :kill) end)

    # What the server will try to send it is not shared.
    [{_id, server_peer}] = Hermetic.peers(RunnerLink.listener())

    assert {:error, :not_shared} =
             Hermetic.cast(
               server_peer,
               {:start, "p", %{cmd: "/bin/true", args: [], cwd: "/tmp", env: %{}}}
             )

    assert :ok = Hermetic.cast(peer, {:hello, ctx.machine.name, Wire.version(), [], %{}})
    Process.sleep(500)

    refute Machines.attached?(ctx.machine.id),
           "attached a runner this server cannot start anything on"
  end

  # Scenario: two current runners hold this machine's token and dial the
  # socket (a runner started by hand with --socket while LocalRunner's is
  # up, or one LocalRunner lost track of when runner.pid went). Hermetic
  # gives the newer one the seat and tells the older `:replaced`. Since
  # a623eef6 the replaced runner waits 10 s and dials afresh with a new
  # Hermetic instance, so it is not "a run already replaced" and takes the
  # seat back; the other is told `:replaced`, waits 10 s, and does the
  # same. Hermetic's own comment on `:replaced` ("fighting it back would
  # only swap them forever") is what now happens.
  # Impact: the machine flips between two runners every 10 s for as long
  # as both live. Each flip is a `Machines.attach` and
  # `Agents.machine_attached`: every agent is told :attached and resumes
  # against a runner that may not hold its process (`gone`), and agents
  # started in one half are on the other runner in the next; output
  # resumes and acks go to whichever holds the seat. LocalRunner never
  # steps in (the machine is attached most of the time). (The WebSocket
  # path swaps too, through `Machines.attach`'s `:close` and the runner's
  # backoff; this is not worse than it, but it is the loop the question
  # asked about.)
  # Severity: LOW (needs a second runner with the token).
  # Fix: a redial after `:replaced` should only take an empty seat: dial
  # with a hello flag the server's `authenticate:` refuses while another
  # peer for the id is up (`Hermetic.whereis/2`), keep retrying slowly
  # until it is free; or have the replaced runner stop dialing and leave
  # it to LocalRunner, which knows which runner is its own.

  test "two runners for this machine settle; they do not swap every 10 s forever", ctx do
    start_supervised!({LoopyardRunner.Link, ctx.link})
    eventually(fn -> Machines.attached?(ctx.machine.id) end, "the first runner attached")

    watch({Machines, :attach, 4})

    start_supervised!(
      Supervisor.child_spec({LoopyardRunner.Link, [{:name, :second_runner} | ctx.link]},
        id: :second_runner
      )
    )

    # The second runner takes the seat.
    assert_receive {:called, ["local" | _]}, 5_000
    drain()

    # Long enough for both to have had their 10 s turn.
    Process.sleep(22_000)
    swaps = drain()

    assert swaps == 0,
           "the machine was attached #{swaps} more times in 22 s by two runners swapping"
  end
end
