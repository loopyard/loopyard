defmodule LoopyardRunner do
  @moduledoc """
  The runner: a small program on each machine that starts processes for a
  mothership, carries their input and output, cleans up after them and reports
  vitals. It does not know what the processes are.

  It is told what to do on its command line (`LoopyardRunner.CLI`): where
  its mothership is, the join token that mothership issued for this machine,
  and what to call the machine. Until then it is idle, which is how the
  mothership can depend on this project for `Loopyard.Wire` without also
  becoming a runner.
  """

  require Logger

  @doc "Where the runner keeps its few files (stderr of running processes)."
  def state_dir do
    Application.get_env(:loopyard_runner, :state_dir) ||
      Path.join(System.user_home() || System.tmp_dir!(), ".loopyard-runner")
  end

  @doc """
  The folders this runner may start processes in (`LoopyardRunner.Roots`),
  or nil when it was not told, as when it is used as a library in tests.
  `loopyard runner start` does not start without them.
  """
  def roots, do: Application.get_env(:loopyard_runner, :roots)

  @doc """
  How to start this runner's Loopyard tools (`LoopyardRunner.MCP`) for one of
  its processes, as an MCP server entry without the process: `"command"`,
  `"args"` and `"env"`. The mothership adds `--agent <proc>`. Nil when the
  runner was not told what program it is (`:program`, set by whatever started
  it: the packed `loopyard` file or `mix runner`).
  """
  def mcp do
    case Application.get_env(:loopyard_runner, :program) do
      {command, args, env} ->
        %{
          "command" => command,
          "args" => args ++ ["mcp", "--home", state_dir()],
          "env" => env
        }

      nil ->
        nil
    end
  end

  @doc """
  How to start an agent that speaks the Agent Client Protocol
  (`LoopyardRunner.Acp`) on this machine: `"command"`, `"args"` and `"env"`,
  to which the mothership adds its flags, `--` and the agent. `"versions"`
  says which versions of each agent are here, "bad" which failed to start
  here and "checked" when the newest was last looked for
  (`LoopyardRunner.Tools.report/0`).
  Nil when the runner was not told what program it is.
  """
  def acp do
    case Application.get_env(:loopyard_runner, :program) do
      {command, args, env} ->
        Map.merge(LoopyardRunner.Tools.report(), %{
          "command" => command,
          "args" => args ++ ["acp", "--home", state_dir()],
          "env" => env
        })

      nil ->
        nil
    end
  end

  @doc """
  Start keeping a link to a mothership: `url`, `token` and `machine`. One
  runner at most works out of a state directory (`LoopyardRunner.Single`).
  Once it holds the folder, and before it links, it takes back the
  processes their keepers kept while no runner ran here
  (`LoopyardRunner.Procs.adopt/1`): a switch, a restart or a crash leaves
  them running, and the `hello` that follows lists them.
  """
  def attach(link) do
    children = [
      LoopyardRunner.Single,
      # Holds this machine awake while the runner runs (`LoopyardRunner.Awake`).
      LoopyardRunner.Awake,
      :adopt,
      LoopyardRunner.Ports,
      {LoopyardRunner.Link, link},
      LoopyardRunner.Vitals
    ]

    Enum.reduce_while(children, :ok, fn
      :adopt, :ok ->
        case LoopyardRunner.Procs.adopt() do
          [] -> :ok
          ids -> Logger.info("runner: took back #{length(ids)} processes from their keepers")
        end

        # A terminal's shell, for its stream to be opened again.
        LoopyardRunner.Shell.adopt()
        # What arrived for a move stays a day for it to go on, and then goes.
        LoopyardRunner.Pack.sweep()

        {:cont, :ok}

      child, :ok ->
        case Supervisor.start_child(LoopyardRunner.Supervisor, child) do
          {:ok, _} -> {:cont, :ok}
          {:error, reason} -> {:halt, {:error, "The runner could not start: #{inspect(reason)}"}}
        end
    end)
  end
end
