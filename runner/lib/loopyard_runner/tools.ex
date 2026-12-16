defmodule LoopyardRunner.Tools do
  @moduledoc """
  The coding agents Loopyard runs, where they are on this machine.

  Loopyard installs what it needs into the runner's own folder
  (`tools/` under `LoopyardRunner.state_dir/0`), so nothing it installs
  touches what the person installed themselves: `codex-acp` (Codex, spoken
  to over ACP) is an npm package kept in `tools/codex-acp`, run with the
  machine's Node or, where there is none, one Loopyard fetched into
  `tools/node`. One the person installed on the PATH is used when Loopyard
  has none of its own.
  """

  alias LoopyardRunner.OS

  @agents %{"codex-acp" => "@agentclientprotocol/codex-acp"}

  def dir, do: Path.join(LoopyardRunner.state_dir(), "tools")

  @doc "Where Loopyard's own Node is, when it fetched one."
  def node_bin, do: Path.join([dir(), "node", "bin"])

  @doc "Each ACP agent found here: name => the program to start."
  def installed do
    for {name, _package} <- @agents, path = find(name), into: %{}, do: {name, path}
  end

  @doc "The program for an agent, or nil when it is not on this machine."
  def find(name) do
    own = Path.join([dir(), name, "node_modules", ".bin", name])

    cond do
      File.exists?(own) -> own
      path = System.find_executable(name) -> path
      true -> on_path(name)
    end
  end

  defp on_path(name) do
    OS.path()
    |> String.split(":", trim: true)
    |> Enum.map(&Path.join(&1, name))
    |> Enum.find(&File.regular?/1)
  end

  @doc "The npm package an agent comes from."
  def package(name), do: @agents[name]
end
