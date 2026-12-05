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
  Start keeping a link to a mothership: `url`, `token` and `machine`. One
  runner at most works out of a state directory (`LoopyardRunner.Single`).
  """
  def attach(link) do
    children = [LoopyardRunner.Single, {LoopyardRunner.Link, link}, LoopyardRunner.Vitals]

    Enum.reduce_while(children, :ok, fn child, :ok ->
      case Supervisor.start_child(LoopyardRunner.Supervisor, child) do
        {:ok, _} -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, "The runner could not start: #{inspect(reason)}"}}
      end
    end)
  end
end
