defmodule LoopyardRunner.UnderKernel do
  @moduledoc """
  The runner as the bundle a machine's kernel runs (`LoopyardKernel`, on
  generic `Keel`): the entry the bundle's manifest names.

    * `enter/1`: the kernel started the runner (`loopyard runner start …`):
      it becomes a runner exactly as when the full program starts it
      (`LoopyardRunner.Program.start/2`), from the same command line, and
      opens its own `loopyard.wire` link, a second Tether connection from
      the same VM with the same key. Whether it reached the server is the
      kernel's health check: the server calls the bundle good once the
      runner it runs has said hello on the machine link with this bundle
      among its facts (`facts/0`, `Loopyard.KernelLink`).
    * `run/1`: a one-shot command started by an agent or by the runner
      (`runner acp`, `runner mcp`, `runner install-agent`), run from the
      same bundle the kernel runs (`Keel.Local`).
    * `idle?/0`: whether the kernel may switch to another bundle now,
      which stops this runner and every process it runs: only when none
      runs. Until then it waits, or an owner presses Update now.
  """

  @doc "Start the runner the kernel runs: `:ok`."
  def enter(%{args: args}) do
    LoopyardRunner.Program.start(args, System.get_env("LOOPYARD_EXE"))
  end

  @doc "A one-shot command: its exit status."
  def run(args), do: LoopyardRunner.Program.run(args)

  @doc """
  Whether the bundle may be switched now: every process here is held by a
  keeper, so runs on through it, and none waits on an answer
  (`LoopyardRunner.Procs.waits_for/0`).
  """
  def idle?, do: LoopyardRunner.Procs.waits_for() == 0

  @doc """
  What the runner adds to its facts when a kernel runs it: the bundle,
  and what the kernel is (its build, OTP, ERTS, Elixir), so the server
  can tell whether this machine's program needs replacing
  (`Loopyard.Machines`) or only its bundle (`Loopyard.KernelLink`).
  """
  def facts do
    case {Keel.running(), Keel.Node.about()} do
      {hash, %{} = about} when is_binary(hash) ->
        %{"kernel" => Map.put(Map.take(about, ~w(build otp erts elixir)), "bundle", hash)}

      _ ->
        %{}
    end
  end
end
