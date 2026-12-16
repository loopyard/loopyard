defmodule LoopyardRunner.Tools do
  @moduledoc """
  The coding agents Loopyard runs, where they are on this machine.

  Loopyard installs what it needs into one folder of its own on the machine
  (`~/.local/share/loopyard-tools`, whichever runner or command put it
  there), so nothing it installs touches what the person installed
  themselves: `codex-acp` (Codex, spoken
  to over ACP) is an npm package kept in `tools/codex-acp`, run with the
  machine's Node or, where there is none, one Loopyard fetched into
  `tools/node`. One the person installed on the PATH is used when Loopyard
  has none of its own.
  """

  alias LoopyardRunner.OS

  @agents %{"codex-acp" => "@agentclientprotocol/codex-acp"}

  def dir,
    do:
      Application.get_env(:loopyard_runner, :tools_dir) ||
        Path.join(System.user_home() || System.tmp_dir!(), ".local/share/loopyard-tools")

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

  @doc """
  `loopyard install NAME` (and `loopyard runner install-agent NAME`, which
  the mothership starts on a machine as it starts an agent): install and
  say how it went. Answers the exit status.
  """
  def main(args) do
    case OptionParser.parse(args, strict: []) do
      {_opts, [name], []} ->
        case install(name) do
          {:ok, _path} -> 0
          {:error, text} -> IO.puts(text) && 1
        end

      _ ->
        IO.puts("Usage: loopyard install claude|codex")
        1
    end
  end

  @doc "What can be installed: Claude Code and each ACP agent, by the name a person types."
  def names, do: ["claude", "codex"]

  @doc """
  Install `name` (`claude` or `codex`) on this machine, saying each step on
  `say` (a line of text). Claude Code comes from Anthropic's own install
  script, which puts it in ~/.local/bin; Codex is codex-acp from npm, with
  Codex itself inside it. Answers `{:ok, program}` or `{:error, text}`.
  """
  def install(name, say \\ &IO.puts/1)

  def install("claude", say) do
    say.("Installing Claude Code with Anthropic's installer (claude.ai/install.sh).")

    case run("/bin/sh", ["-c", "curl -fsSL https://claude.ai/install.sh | bash"], say) do
      0 ->
        case on_path("claude") do
          nil -> {:error, "The installer finished, but claude is not where it said it would be."}
          path -> done(say, "Claude Code", path)
        end

      status ->
        {:error, "Claude Code's installer stopped (status #{status})."}
    end
  end

  def install("codex", say), do: install("codex-acp", say)

  def install("codex-acp" = name, say) do
    with {:ok, npm} <- npm(say) do
      target = Path.join(dir(), name)
      File.mkdir_p!(target)
      say.("Installing Codex (#{package(name)}) into #{target}.")

      args =
        ~w(install --no-audit --no-fund --loglevel=error --prefix) ++
          [target, package(name) <> "@latest"]

      case run(npm, args, say, [{"PATH", Path.dirname(npm) <> ":" <> OS.path()}]) do
        0 -> done(say, "Codex", Path.join([target, "node_modules", ".bin", name]))
        status -> {:error, "npm could not install Codex (status #{status})."}
      end
    end
  end

  def install(name, _say),
    do: {:error, "Loopyard does not install #{name}. It installs: #{Enum.join(names(), ", ")}."}

  defp done(say, what, path) do
    if File.exists?(path) do
      say.("#{what} is installed: #{path}")
      {:ok, path}
    else
      {:error, "#{what} did not install: #{path} is not there."}
    end
  end

  # The machine's npm, or the one with the Node Loopyard fetches for itself.
  defp npm(say) do
    case on_path("npm") do
      nil -> fetch_node(say)
      npm -> {:ok, npm}
    end
  end

  @dist "https://nodejs.org/dist"

  defp fetch_node(say) do
    with {:ok, platform} <- node_platform(),
         {:ok, version} <- node_lts() do
      file = "node-#{version}-#{platform}.tar.gz"

      say.(
        "This machine has no Node, which Codex needs. Fetching Node #{version} for Loopyard's own use."
      )

      tmp = Path.join(dir(), "node.part")
      File.rm_rf!(tmp)
      File.mkdir_p!(tmp)

      script = ~s(curl -fsSL "$0" | tar xz -C "$1" --strip-components 1)

      case run("/bin/sh", ["-c", script, "#{@dist}/#{version}/#{file}", tmp], say) do
        0 ->
          File.rm_rf!(Path.join(dir(), "node"))
          File.rename!(tmp, Path.join(dir(), "node"))
          {:ok, Path.join(node_bin(), "npm")}

        _ ->
          File.rm_rf!(tmp)
          {:error, "Node could not be fetched from nodejs.org."}
      end
    end
  end

  defp node_platform do
    os =
      case :os.type() do
        {:unix, :darwin} -> "darwin"
        {:unix, :linux} -> "linux"
        _ -> nil
      end

    arch =
      case :erlang.system_info(:system_architecture) |> to_string() do
        "aarch64" <> _ -> "arm64"
        "arm64" <> _ -> "arm64"
        "x86_64" <> _ -> "x64"
        _ -> nil
      end

    if os && arch,
      do: {:ok, "#{os}-#{arch}"},
      else: {:error, "Loopyard cannot fetch Node for this machine. Install Node, then try again."}
  end

  # The newest long-term release.
  defp node_lts do
    with {json, 0} <- System.cmd("curl", ["-fsSL", "#{@dist}/index.json"], stderr_to_stdout: true),
         {:ok, list} <- JSON.decode(json),
         %{"version" => version} <- Enum.find(list, &(&1["lts"] not in [nil, false])) do
      {:ok, version}
    else
      _ -> {:error, "Could not reach nodejs.org to find Node."}
    end
  end

  # A command whose output is said a line at a time, as it comes.
  defp run(cmd, args, say, env \\ []) do
    port =
      Port.open({:spawn_executable, String.to_charlist(cmd)}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        {:line, 65_536},
        {:args, args},
        {:env,
         for(
           {k, v} <- Map.merge(%{"PATH" => OS.path()}, Map.new(env)),
           do: {String.to_charlist(k), String.to_charlist(v)}
         )}
      ])

    collect(port, say, [])
  end

  defp collect(port, say, partial) do
    receive do
      {^port, {:data, {:noeol, chunk}}} ->
        collect(port, say, [partial, chunk])

      {^port, {:data, {:eol, chunk}}} ->
        line =
          [partial, chunk] |> IO.iodata_to_binary() |> String.replace(~r/\e\[[0-9;]*[A-Za-z]/, "")

        if String.trim(line) != "", do: say.(line)
        collect(port, say, [])

      {^port, {:exit_status, status}} ->
        status
    end
  end
end
