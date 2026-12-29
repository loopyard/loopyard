defmodule Loopyard.LocalRunner do
  @moduledoc """
  Keeps a runner going on the machine Loopyard itself runs on.

  The runner is a separate process on purpose: it owns the agents' processes,
  so it must outlive a mothership restart. It is started detached and left
  running; when the mothership comes back the runner reattaches by itself.
  This module only starts one when none is attached and none is alive.

  **Taking the server's build.** After a deploy the runner it started is
  still the build before (`build/0` differs from its "build" fact). It is
  the first machine of the pass that rolls a deploy's runner code out
  (`Loopyard.Updates`), so it is told as soon as that begins. One
  that says it can (`"restarts"`) is told `{:restart, build, :idle}`: it
  stops once every process is held by a keeper and none waits on an
  answer, saying what it waits for meanwhile, and this module starts the
  new program, whose kernel runs the new runner, which takes the processes
  back. A runner from before keepers holds its agents itself, so stopping
  it would end them: it is replaced only when it runs no process (or when
  an owner presses Update now, `replace_now/0`), and the machine page says
  it is waiting for its agents.

  It reaches this server through a Unix socket (`Loopyard.RunnerLink`),
  not the network.

  From the packed program the runner is that same program, run as
  `loopyard runner start`. From a checkout it is `mix runner` in `runner/`.
  """
  use GenServer
  use Loopyard.StateVersion, version: 1, keys: [:unattached_since, :launched, :told]
  require Logger

  alias Loopyard.Machines

  @runner_dir Path.expand("../../runner", __DIR__)
  @check_ms 5_000
  # A runner that is alive but has not attached for this long is replaced.
  @stuck_ms 60_000

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  # A compatible runner can outlive an upgrade that added ACP. Its generic
  # process launcher can run the bridge in the current local executable.
  @doc false
  def with_bridge("local", facts, exe) when is_binary(exe) do
    Map.put_new_lazy(facts, "acp", fn ->
      %{
        "command" => exe,
        "args" => ["runner", "acp", "--home", Loopyard.path("runner")],
        "env" => %{},
        "versions" => LoopyardRunner.Tools.installed()
      }
    end)
  end

  def with_bridge(_, facts, _), do: facts

  @doc "A runner that speaks an older vocabulary tried to attach as `machine`."
  def outdated("local") do
    if Process.whereis(__MODULE__), do: send(__MODULE__, :replace)
    :ok
  end

  def outdated(_machine), do: :ok

  @doc "This server's build, which the runner on its machine should be: nil from a checkout."
  def build, do: Application.get_env(:loopyard, :build) || LoopyardRunner.Upgrade.own()

  @doc """
  Update now on this machine's page: the runner stops at once for the
  server's build (a runner from before keepers is ended, and its agents
  with it; each keeps its conversation and starts again with its next
  message).
  """
  def replace_now, do: GenServer.call(__MODULE__, :replace_now)

  @doc """
  End every process a keeper holds for this server's own runner
  (`LoopyardRunner.Keeper`), in `state_dir`, its folder: what `loopyard
  server stop --agents` promises. A keeper outlives its runner by design,
  so stopping the runner alone leaves every agent running. Answers how
  many keepers were ended.
  """
  def end_kept(state_dir \\ Loopyard.path("runner")) do
    with true <- File.dir?(state_dir),
         keeper when keeper != nil <- LoopyardRunner.Systems.keeper(),
         {:ok, dir} <- keeper.dir(state_dir) do
      keeper.end_all(dir)
    else
      _ -> 0
    end
  end

  @doc """
  Its turn in the pass has come (`Loopyard.Updates`): the runner here is
  told now, rather than at the next look, to stop for the server's build
  once nothing would be cut.
  """
  def follow do
    if Process.whereis(__MODULE__), do: send(__MODULE__, :follow)
    :ok
  end

  @impl true
  def init(nil) do
    Machines.local()
    # A runner that outlived the last mothership needs a moment to reattach.
    Process.send_after(self(), :check, 3_000)
    {:ok, %{unattached_since: nil, launched: nil, told: nil}}
  end

  @impl true
  def handle_call(:replace_now, _from, state) do
    facts = Machines.facts("local")

    cond do
      not Machines.attached?("local") ->
        {:reply, :offline, state}

      not outdated?(facts) ->
        {:reply, :unavailable, state}

      facts["restarts"] == true ->
        Machines.send_to("local", {:restart, build(), :now})
        {:reply, :ok, state}

      pid = alive() ->
        Logger.warning("local runner #{pid} is build #{facts["build"]}; ending it now, as asked")
        System.cmd("kill", [Integer.to_string(pid)], stderr_to_stdout: true)
        {:reply, :ok, state}

      true ->
        {:reply, :unavailable, state}
    end
  end

  @impl true
  def handle_info(:check, state) do
    state =
      cond do
        Machines.attached?("local") ->
          follow_build(%{state | unattached_since: nil})

        pid = alive() ->
          since = state.unattached_since || now()

          if now() - since > @stuck_ms do
            Logger.warning("local runner #{pid} is running but not attached; replacing it")
            System.cmd("kill", [Integer.to_string(pid)], stderr_to_stdout: true)
            %{state | unattached_since: nil}
          else
            %{state | unattached_since: since}
          end

        # No socket to reach this server by (`Loopyard.RunnerLink` said why).
        not Loopyard.RunnerLink.listening?() ->
          state

        true ->
          launch()
          %{state | unattached_since: now(), launched: alive()}
      end

    # Asked for only now: a launch can take a while (it builds the runner
    # first), and the next look must come after it, not during it.
    Process.send_after(self(), :check, @check_ms)
    {:noreply, state}
  end

  def handle_info(:follow, state) do
    if Machines.attached?("local"),
      do: {:noreply, follow_build(%{state | told: nil})},
      else: {:noreply, state}
  end

  # The runner left over from an older Loopyard cannot be talked to. It is
  # ended here; the next look finds none and starts the current one.
  # Only a runner this server did not start itself: one it started is
  # from its own build, so whatever was outdated was something else.
  def handle_info(:replace, state) do
    with pid when is_integer(pid) <- alive(), false <- pid == state.launched do
      Logger.info("local runner #{pid} is from an older version; replacing it")
      System.cmd("kill", [Integer.to_string(pid)], stderr_to_stdout: true)
    end

    {:noreply, %{state | unattached_since: nil}}
  end

  @doc false
  # Whether the attached runner's facts say another build than this server's.
  # A build whose runner code, kernel and Erlang are what it runs already is
  # not another one to it: a deploy that changed only the server leaves it,
  # and its link, alone.
  def outdated?(facts) do
    server = build()
    runner = facts["build"]
    is_binary(server) and is_binary(runner) and server != runner and not same_code?(facts)
  end

  @runs ~w(build otp erts elixir)

  defp same_code?(%{"kernel" => %{"build" => _, "bundle" => bundle} = kernel})
       when is_binary(bundle) do
    match?(%{hash: ^bundle}, Loopyard.Bundle.current()) and
      Map.take(kernel, @runs) == Map.take(LoopyardKernel.about(), @runs)
  end

  defp same_code?(_facts), do: false

  # How often a runner told to restart is told again (it waits by itself,
  # and says why; this only covers a word lost on the way).
  @tell_ms 60_000

  defp follow_build(state) do
    facts = Machines.facts("local")

    cond do
      not outdated?(facts) ->
        %{state | told: nil}

      # Not before the pass over the machines begins with this one
      # (`Loopyard.Updates.may_take?/1`), which is at once after a deploy.
      not Loopyard.Updates.may_take?("local") ->
        state

      facts["restarts"] == true ->
        had = facts["build"]

        case state.told do
          {^had, at} when is_integer(at) ->
            if now() - at >= @tell_ms, do: tell_restart(state, facts), else: state

          _ ->
            tell_restart(state, facts)
        end

      true ->
        replace_when_idle(state, facts)
    end
  end

  defp tell_restart(state, facts) do
    Machines.send_to("local", {:restart, build(), :idle})
    %{state | told: {facts["build"], now()}}
  end

  # A runner from before keepers: replaced only while it runs nothing,
  # since its agents would end with it. Until then the page says so.
  defp replace_when_idle(state, facts) do
    case running_procs() do
      0 ->
        with pid when is_integer(pid) <- alive() do
          Logger.info(
            "local runner #{pid} is build #{facts["build"]}, not #{build()}, and runs nothing; " <>
              "replacing it"
          )

          System.cmd("kill", [Integer.to_string(pid)], stderr_to_stdout: true)
        end

        state

      n when is_integer(n) ->
        if facts["update"] != %{"state" => "waiting", "build" => build(), "agents" => n},
          do: Machines.update("local", %{"state" => "waiting", "build" => build(), "agents" => n})

        state

      nil ->
        state
    end
  end

  # What the runner here runs now, as its vitals say: nil before it said.
  defp running_procs do
    case Enum.find(Machines.list(), &(&1.machine.id == "local")) do
      %{vitals: %{"procs" => rows}} when is_list(rows) -> length(rows)
      _ -> nil
    end
  end

  defp launch do
    machine = Machines.local()
    log = Loopyard.path("runner.log")

    flags = [
      "--url",
      "http://127.0.0.1:#{Application.fetch_env!(:loopyard, :port)}",
      "--token-file",
      Machines.local_token_file(),
      "--name",
      machine.name,
      "--home",
      Loopyard.path("runner"),
      "--socket",
      Loopyard.RunnerLink.path()
      | Enum.flat_map(paths(), &["--path", &1]) ++ Loopyard.Demo.without()
    ]

    with {:ok, command, opts} <- command(flags) do
      # The command and its flags reach the shell as its own arguments, so
      # nothing in them is ever read as shell.
      script = ~s(nohup "$@" >>"$RUNNER_LOG" 2>&1 </dev/null & echo $! >"$RUNNER_PID")
      env = [{"RUNNER_LOG", log}, {"RUNNER_PID", pid_file()}] ++ Keyword.get(opts, :env, [])

      Logger.info("starting the local runner (log: #{log})")

      System.cmd(
        "/bin/sh",
        ["-c", script, "loopyard-runner" | command],
        [env: env, stderr_to_stdout: true] ++ Keyword.take(opts, [:cd])
      )
    end
  rescue
    error -> Logger.error("could not start the local runner: #{Exception.message(error)}")
  end

  defp command(flags) do
    case Loopyard.CLI.exe() do
      exe when is_binary(exe) ->
        {:ok, [exe, "runner", "start" | flags], []}

      nil ->
        opts = [
          cd: @runner_dir,
          env: [{"MIX_ENV", "prod"}, {"MIX_BUILD_PATH", Path.join(@runner_dir, "_build/prod")}]
        ]

        # Built here, while waiting, so the runner itself starts in a moment
        # and is not taken for one that hangs.
        case System.cmd("mix", ["compile"], [stderr_to_stdout: true] ++ opts) do
          {_out, 0} ->
            {:ok, ["mix", "runner" | flags], opts}

          {out, status} ->
            Logger.error(
              "the local runner did not build (exit #{status}): #{String.slice(out, -800, 800)}"
            )

            :error
        end
    end
  end

  # The pid of the runner this module last started, if it is still running.
  # It is known by the token file among its arguments, which no other process
  # is given and which stays in view at every stage of its start (nohup, the
  # launcher or mix, the Erlang VM); its name changes on the way.
  defp alive do
    with {:ok, text} <- File.read(pid_file()),
         {pid, _} <- Integer.parse(String.trim(text)),
         {command, 0} <-
           System.cmd("ps", ["-o", "command=", "-p", Integer.to_string(pid)],
             stderr_to_stdout: true
           ),
         true <- String.contains?(command, Machines.local_token_file()) do
      pid
    else
      _ -> nil
    end
  end

  # Where the runner may start agents: what `server start --path` said, or
  # the home folder (`Loopyard.CLI.runner_paths/1`).
  defp paths,
    do: Application.get_env(:loopyard, :runner_paths) || Loopyard.CLI.runner_paths([])

  defp pid_file, do: Loopyard.path("runner.pid")
  defp now, do: System.monotonic_time(:millisecond)
end
