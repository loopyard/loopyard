defmodule LoopyardRunner.UnderKernel do
  @moduledoc """
  The runner as the layer a machine's boot layer runs on the link
  (`LoopyardKernel` and `LoopyardLink`, on generic `Keel`): the entry the
  layer's manifest names.

    * `enter/1`: the boot layer started the runner (`loopyard runner start
      …`): it becomes a runner exactly as when the full program starts it
      (`LoopyardRunner.Program.start/2`), from the same command line, and
      opens its own `loopyard.wire` link, a second Tether connection from
      the same VM with the same key. Whether it reached the server is the
      stack's health check: the server calls the stack good once the
      runner in it has said hello on the machine link with this stack
      among its facts (`facts/0`, `Loopyard.KernelLink`).
    * `run/1`: a one-shot command started by an agent or by the runner
      (`runner acp`, `runner mcp`, `runner install-agent`), run from the
      same stack (`Keel.Local`).
    * `waits/0`: what switching to another stack now, which stops this
      runner, would cut off. Until nothing would be, the boot layer waits,
      or an owner presses Update.

  ## Its state

  What the runner keeps in its folder and must be able to read back
  (`state/0`) has a format number, which the boot layer keeps
  (`Keel.State`). To change a format: raise `version`, name the module
  that changes the old one (`"migrate"`, a `Keel.State`), and keep the
  number changed from in `reads`. The boot layer copies aside the files it
  touches, runs it once, and puts them back if the new stack does not prove
  itself. Processes that outlive the runner (its keepers) have a rule of
  their own (`LoopyardRunner.Keeper`, Versions).
  """

  @state %{"name" => "runner", "version" => 1, "reads" => [1]}

  @doc "The format of what the runner keeps in its folder, for its layer's manifest."
  def state, do: @state

  @doc "Start the runner the boot layer runs: `:ok`."
  def enter(%{args: args}) do
    LoopyardRunner.Program.start(args, System.get_env("LOOPYARD_EXE"))
  end

  @doc "A one-shot command: its exit status."
  def run(args), do: LoopyardRunner.Program.run(args)

  @doc """
  What switching now would cut off, in words, or nil: every process here
  that no keeper holds, and every request one waits on an answer to
  (`LoopyardRunner.Procs.waits/0`).
  """
  def waits, do: LoopyardRunner.Procs.waits()

  @doc """
  What the runner adds to its facts when a boot layer runs it: the stack,
  and what the boot layer is (its build, OTP, ERTS, Elixir), so the server
  can tell whether this machine's program needs replacing
  (`Loopyard.Machines`) or only its layers (`Loopyard.KernelLink`).
  """
  def facts do
    case {Keel.running(), Keel.Stack.about()} do
      {hash, %{} = about} when is_binary(hash) ->
        %{"kernel" => Map.put(Map.take(about, ~w(build otp erts elixir)), "bundle", hash)}

      _ ->
        %{}
    end
  end

  @doc "Whether the kernel under this runner is linked to the server."
  def linked?, do: match?(%{"up" => true}, Keel.Link.standing())

  @doc """
  What the boot layer does or waits for (`Keel.Stack.standing/0`) and how
  the link stands (`Keel.Link.standing/0`), or nil with no boot layer: said
  over the machine link, so the server can say why the kernel link is not
  up while it is not.
  """
  def standing do
    if Keel.Stack.about(),
      do: %{"stack" => Keel.Stack.standing(), "link" => Keel.Link.standing()}
  end
end
