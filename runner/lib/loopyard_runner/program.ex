defmodule LoopyardRunner.Program do
  @moduledoc """
  The runner as a program: `loopyard runner start` and its short
  commands, the same whether the full program starts them
  (`Loopyard.Application`) or the kernel does (`LoopyardRunner.UnderKernel`).
  """

  alias LoopyardRunner.Login

  @doc """
  Become a runner for the server `args` name (`LoopyardRunner.CLI.start/2`),
  beside the caller: a machine asking to join waits for an owner, as long
  as an hour. What ends it (turned away, removed, a mistake in the line)
  is said and stops the program.
  """
  def start(args, exe) do
    # The runner's Loopyard tools are this same file (`runner mcp`).
    if exe, do: Application.put_env(:loopyard_runner, :program, {exe, ["runner"], %{}})

    spawn(fn ->
      Process.group_leader(self(), Process.whereis(:user))
      :io.setopts(:standard_io, encoding: :unicode)

      case LoopyardRunner.CLI.start(args, removed: &removed/1, exe: exe) do
        :ok -> :ok
        {:error, text} -> quit(LoopyardRunner.CLI.failed(args, text))
        {:gone, text} -> gone(text)
      end
    end)

    :ok
  end

  @doc "A one-shot command, its exit status: `acp`, `mcp`, `install-agent`."
  def run(["acp" | args]), do: LoopyardRunner.Acp.main(args)
  def run(["mcp" | args]), do: if(LoopyardRunner.MCP.main(args) == :ok, do: 0, else: 1)
  def run(["install-agent" | args]), do: LoopyardRunner.Tools.main(args)
  def run(_args), do: 2

  @doc "Say `text` on standard error and stop with 1."
  def quit(text) do
    IO.puts(:stderr, text)
    Keel.Stack.leaving()
    System.halt(1)
  end

  @doc """
  A runner turned away, or whose request ran out, or with no key to run
  as: it says so and stops. One that launchd keeps going takes itself off
  first, or launchd would start it again, and it would ask nobody about
  nothing. One started by hand beside a login item says how to stop that.
  """
  def gone(text, status \\ 1) do
    launchd? = System.get_env("XPC_SERVICE_NAME") == Login.label(:runner)

    text =
      if !launchd? and Login.installed?(:runner),
        do:
          text <>
            "\nIt is also set to start at login. To stop that: " <>
            "#{System.get_env("LOOPYARD_EXE") || "loopyard"} runner uninstall",
        else: text

    # Said first: taking itself off launchd stops this process.
    if status == 0 do
      :io.setopts(:standard_io, encoding: :unicode)
      IO.puts(text)
    else
      IO.puts(:stderr, text)
    end

    # Nothing of it is left running: the processes its keepers hold
    # past it end too (`LoopyardRunner.Keeper`).
    LoopyardRunner.Procs.end_all()
    LoopyardRunner.Awake.let_go()
    if launchd?, do: Login.uninstall(:runner)
    Keel.Stack.leaving()
    System.halt(status)
  end

  @doc """
  An owner removed this machine while its runner ran: the runner forgets
  its key and stops for good, cleanly, and is not started again.
  """
  def removed(server), do: gone(LoopyardRunner.CLI.removed(server), 0)
end
