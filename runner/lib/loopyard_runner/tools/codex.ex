defmodule LoopyardRunner.Tools.Codex do
  @behaviour LoopyardRunner.Tools.Installer
  import LoopyardRunner.Tools, except: [install: 2, versions: 1, run_env: 1]
  alias LoopyardRunner.OS
  @codex "@agentclientprotocol/codex-acp"
  # codex-acp is a JavaScript module for a current Node; an older Node on
  # the machine is left to the person, and Loopyard uses its own.
  @node_min 20
  @room_mb 400

  defp node_dist,
    do: Application.get_env(:loopyard_runner, :node_dist, "https://nodejs.org/dist")

  def title, do: "Codex"

  defp codex_program(version),
    do: Path.join([dir(), "codex-acp", version, "node_modules", ".bin", "codex-acp"])

  def versions do
    newest_first(
      for v <- ls(Path.join(dir(), "codex-acp")),
          path = codex_program(v),
          File.exists?(path),
          do: {v, path}
    )
  end

  def install(version, say) do
    with {:ok, npm} <- npm(say),
         {:ok, version} <- npm_version(npm, version) do
      target = Path.join([dir(), "codex-acp", version])

      if File.exists?(codex_program(version)) do
        {:ok, codex_program(version)}
      else
        with :ok <- room(@room_mb), do: npm_install(npm, version, target, say)
      end
    end
  end

  defp npm_install(npm, version, target, say) do
    part = part(target)
    say.("Installing Codex (#{@codex} #{version}).")

    args =
      ~w(install --no-audit --no-fund --loglevel=error --prefix) ++
        [part, "#{@codex}@#{version}"]

    case run(npm, args, say, [{"PATH", Path.dirname(npm) <> ":" <> OS.path()}]) do
      0 ->
        # npm's links in .bin are relative, so the folder moves whole.
        settle(part, target, &File.exists?(Path.join(&1, "node_modules/.bin/codex-acp")))
        done(say, "Codex #{version}", codex_program(version))

      status ->
        File.rm_rf!(part)

        {:error,
         "Codex #{version} could not be installed: npm stopped (status #{status}). Nothing was changed."}
    end
  end

  @doc """
  Codex runs with Loopyard's own Node when it has fetched one (kept up to
  date by `refresh/1`), else the machine's when it is new enough. Either
  way the PATH is the agents' own (`OS.path/0`), without the packed
  program's runtime the bridge itself runs on.
  """
  def run_env do
    if own_node?(),
      do: [{"PATH", node_bin() <> ":" <> OS.path()}],
      else: [{"PATH", OS.path()}]
  end

  @doc "The newest codex-acp npm has: `{:ok, version}` or `{:error, text}`."
  def latest do
    with {:ok, npm} <- npm(fn _ -> :ok end), do: npm_version(npm, nil)
  end

  @doc """
  Loopyard's own Node, when it has one, moved on to the newest long-term
  release: fetched beside the one in use (`TOOLS/node/VERSION`), which
  agents already running keep; the two newest are kept. A machine whose
  own Node Codex uses is left as it is.
  """
  def refresh(say) do
    with true <- own_node?(),
         {:ok, version} <- node_lts(),
         false <- File.regular?(Path.join([dir(), "node", version, "bin", "node"])),
         {:ok, _npm} <- fetch_node(version, say) do
      prune_node()
    else
      {:error, _} = error -> error
      _ -> :ok
    end
  end

  defp own_node?, do: File.regular?(Path.join(node_bin(), "node"))

  defp prune_node do
    root = Path.join(dir(), "node")

    for {_v, name} <- node_dirs(root) |> Enum.drop(2),
        do: File.rm_rf(Path.join(root, name))

    :ok
  end

  # --- npm and Node ---

  defp npm_version(npm, version) do
    spec = "#{@codex}@#{version || "latest"}"

    case System.cmd(npm, ["view", spec, "version"],
           stderr_to_stdout: true,
           env: [{"PATH", Path.dirname(npm) <> ":" <> OS.path()}]
         ) do
      {out, 0} ->
        case out |> String.split("\n", trim: true) |> List.last() do
          v when is_binary(v) -> with :ok <- version?(String.trim(v)), do: {:ok, String.trim(v)}
          _ -> {:error, "npm has no #{spec}."}
        end

      {out, _} ->
        if out =~ ~r/ENOTFOUND|ETIMEDOUT|EAI_AGAIN|ECONNREFUSED|ECONNRESET|network/i,
          do: {:error, "Codex could not be fetched: the npm registry could not be reached."},
          else: {:error, "npm has no #{spec}."}
    end
  end

  # Loopyard's own npm when it has fetched a Node, else the machine's when
  # its Node is new enough, else a Node fetched for Loopyard's own use.
  defp npm(say) do
    own = Path.join(node_bin(), "npm")

    with false <- own_node?(),
         node when is_binary(node) <- machine_node(),
         npm = Path.join(Path.dirname(node), "npm"),
         true <- File.regular?(npm) do
      {:ok, npm}
    else
      true -> {:ok, own}
      _ -> with({:ok, version} <- node_lts(), do: fetch_node(version, say))
    end
  end

  @doc false
  # The machine's own Node (not Loopyard's), when it is #{@node_min} or newer.
  def machine_node do
    node =
      OS.path()
      |> String.split(":", trim: true)
      |> Enum.reject(&(&1 == node_bin()))
      |> Enum.map(&Path.join(&1, "node"))
      |> Enum.find(&File.regular?/1)

    with node when is_binary(node) <- node,
         {:ok, {"v" <> v, 0}} <- LoopyardRunner.OS.Probe.run(node, ["--version"], 8_000),
         {major, _} <- Integer.parse(v),
         true <- major >= @node_min do
      node
    else
      _ -> nil
    end
  end

  defp fetch_node(version, say) do
    with {:ok, os, arch} <- os_arch(),
         :ok <- room(200) do
      file = "node-#{version}-#{os}-#{arch}.tar.gz"
      target = Path.join([dir(), "node", version])

      say.("Fetching Node #{version} for Loopyard's own use.")

      tmp = part(target)
      script = ~s(curl -fsSL --connect-timeout 20 "$0" | tar xz -C "$1" --strip-components 1)

      case run("/bin/sh", ["-c", script, "#{node_dist()}/#{version}/#{file}", tmp], say) do
        0 ->
          settle(tmp, target, &File.regular?(Path.join([&1, "bin", "node"])))
          {:ok, Path.join([target, "bin", "npm"])}

        _ ->
          File.rm_rf!(tmp)
          {:error, "Codex could not be fetched: Node could not be fetched from nodejs.org."}
      end
    end
  end

  # The newest long-term release.
  defp node_lts do
    with {:ok, json} <- fetch("#{node_dist()}/index.json"),
         {:ok, list} <- JSON.decode(json),
         %{"version" => version} <- Enum.find(list, &(&1["lts"] not in [nil, false])) do
      {:ok, version}
    else
      _ -> {:error, "Codex could not be fetched: nodejs.org could not be reached to find Node."}
    end
  end
end
