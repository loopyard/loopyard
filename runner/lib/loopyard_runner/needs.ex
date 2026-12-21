defmodule LoopyardRunner.Needs do
  @moduledoc """
  What a coding agent needs from the machine that Loopyard does not bring
  itself, said as the machine's "needs" fact so its page can say plainly
  what is missing before the first agent trips on it. Each need is a
  module (this behaviour); each system's profile (`LoopyardRunner.Systems`)
  lists the ones it has. Loopyard only looks: it installs no system
  software (Node, which Codex needs, it fetches for its own use instead).

    * `"command-line-tools"` (macOS): Apple's command line tools, or Xcode.
      Without them `/usr/bin/git` and the compilers are stand-ins that ask
      to install the tools, in a window, on a Mac nobody may be at.
    * `"git"`: a git that works.

  The fact is `%{name => "here" | "missing"}`. A runner from before it
  says nothing, and the page says nothing either.
  """

  @callback name() :: String.t()
  @callback here?() :: boolean()

  @doc "Each need of this system, by name: `\"here\"` or `\"missing\"`."
  def report do
    for need <- LoopyardRunner.Systems.current().needs(),
        into: %{},
        do: {need.name(), if(need.here?(), do: "here", else: "missing")}
  rescue
    _ -> %{}
  end

  @doc "Whether this system needs `module` and lacks it."
  def lacks?(module),
    do: module in LoopyardRunner.Systems.current().needs() and not module.here?()

  @doc false
  def search_path,
    do: Application.get_env(:loopyard_runner, :needs_path) || LoopyardRunner.OS.path()

  defmodule CommandLineTools do
    @moduledoc """
    Apple's command line tools (or Xcode): `xcode-select -p` names a
    folder that is there. Asking it opens nothing, unlike running the
    `/usr/bin` stand-ins.
    """
    @behaviour LoopyardRunner.Needs
    @impl true
    def name, do: "command-line-tools"

    @impl true
    def here? do
      exe = Application.get_env(:loopyard_runner, :xcode_select, "/usr/bin/xcode-select")

      case LoopyardRunner.OS.Probe.run(exe, ["-p"], 5_000) do
        {:ok, {out, 0}} -> out |> String.trim() |> File.dir?()
        _ -> false
      end
    end
  end

  defmodule Git do
    @moduledoc """
    A git on the PATH. On a system that needs the command line tools,
    `/usr/bin/git` counts only when they are there: without them it is a
    stand-in that asks to install them.
    """
    @behaviour LoopyardRunner.Needs
    @impl true
    def name, do: "git"

    @impl true
    def here? do
      LoopyardRunner.Needs.search_path()
      |> String.split(":", trim: true)
      |> Enum.map(&Path.join(&1, "git"))
      |> Enum.filter(&File.regular?/1)
      |> Enum.any?(fn git ->
        git != "/usr/bin/git" or
          not LoopyardRunner.Needs.lacks?(LoopyardRunner.Needs.CommandLineTools)
      end)
    end
  end
end
