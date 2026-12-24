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

  defp npm_registry,
    do: Application.get_env(:loopyard_runner, :npm_registry, "https://registry.npmjs.org")

  # npm's own registry unless one is set for Loopyard (a test's, out of
  # reach): a person's own `.npmrc` mirror is otherwise left alone.
  defp registry_args do
    case Application.get_env(:loopyard_runner, :npm_registry) do
      nil -> []
      url -> ["--registry", url]
    end
  end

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
        [part, "#{@codex}@#{version}"] ++ registry_args()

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

  @doc """
  Whether the codex-acp at `path` runs here: it says its version, and so
  does the Codex it carries (`codex` beside it), both with the Node agents
  use (`run_env/0`). That proves the package, Node and Codex's own program
  for this machine are there and start, which being on disk does not.
  """
  def runs?(path) do
    codex = Path.join(Path.dirname(path), "codex")

    says? =
      &match?({:ok, {_out, 0}}, LoopyardRunner.OS.Probe.run(&1, ["--version"], 15_000, run_env()))

    says?.(path) and (not File.exists?(codex) or says?.(codex))
  end

  @doc """
  The newest codex-acp, from the npm registry itself (its `latest` tag),
  so a server with no npm or Node can learn it.
  """
  def release do
    case fetch("#{npm_registry()}/#{String.replace(@codex, "/", "%2f")}/latest") do
      {:ok, body} ->
        with {:ok, %{"version" => v}} when is_binary(v) <- JSON.decode(body),
             :ok <- version?(v) do
          {:ok, v}
        else
          _ -> {:error, "The npm registry did not say which Codex is newest."}
        end

      _ ->
        {:error, "Codex could not be looked for: the npm registry could not be reached."}
    end
  end

  @doc "The newest long-term Node, as nodejs.org lists it: `{:ok, \"v24.12.0\"}` or `{:error, text}`."
  def node_release, do: node_lts()

  @doc """
  Loopyard's own Node at `version` (`v24.12.0`), fetched beside the one in
  use when this machine runs its own and does not have it; the two newest
  are kept, and the one in use (`LoopyardRunner.Tools.node_bin/0`) is never
  removed. A machine whose own Node Codex uses is left as it is.
  """
  def node(version, say) do
    with true <- own_node?(),
         false <- File.regular?(Path.join([dir(), "node", version, "bin", "node"])),
         {:ok, _npm} <- fetch_node(version, say) do
      prune_node()
    else
      {:error, _} = error -> error
      _ -> :ok
    end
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
    named = LoopyardRunner.Tools.named("node")

    for {_v, name} <- node_dirs(root) |> Enum.drop(2),
        name != named,
        do: File.rm_rf(Path.join(root, name))

    :ok
  end

  # --- npm and Node ---

  defp npm_version(npm, version) do
    spec = "#{@codex}@#{version || "latest"}"

    case System.cmd(npm, ["view", spec, "version"] ++ registry_args(),
           stderr_to_stdout: true,
           env: [{"PATH", Path.dirname(npm) <> ":" <> OS.path()}]
         ) do
      {out, 0} ->
        # npm's own words come with it ("npm notice New minor version of
        # npm available!", a warning about a setting), after the answer as
        # well as before: the answer is the line that is a version.
        lines = out |> String.split("\n", trim: true) |> Enum.map(&String.trim/1)

        case Enum.filter(lines, &(version?(&1) == :ok)) |> List.last() do
          v when is_binary(v) ->
            {:ok, v}

          nil ->
            case Enum.reject(lines, &String.starts_with?(&1, "npm ")) |> List.last() do
              v when is_binary(v) -> version?(v)
              _ -> {:error, "npm has no #{spec}."}
            end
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

  # Node's build for this machine, checked against the SHA-256 nodejs.org
  # lists for it (`SHASUMS256.txt`) before it is unpacked.
  defp fetch_node(version, say) do
    with {:ok, os, arch} <- os_arch(),
         :ok <- room(200),
         file = "node-#{version}-#{os}-#{arch}.tar.gz",
         {:ok, sum} <- node_sum(version, file) do
      target = Path.join([dir(), "node", version])

      say.("Fetching Node #{version} for Loopyard's own use.")

      tmp = part(target)
      tarball = Path.join(tmp, file)

      fetched =
        run(
          "curl",
          [
            "-fsSL",
            "--connect-timeout",
            "20",
            "-o",
            tarball,
            "#{node_dist()}/#{version}/#{file}"
          ],
          say
        )

      cond do
        fetched != 0 ->
          File.rm_rf!(tmp)
          {:error, "Codex could not be fetched: Node could not be fetched from nodejs.org."}

        sha256(tarball) != sum ->
          File.rm_rf!(tmp)

          {:error,
           "Node #{version} came down incomplete or changed (its checksum did not match), so it was not kept."}

        run("tar", ["xzf", tarball, "-C", tmp, "--strip-components", "1"], say) != 0 ->
          File.rm_rf!(tmp)
          {:error, "Node #{version} could not be unpacked."}

        true ->
          File.rm!(tarball)
          settle(tmp, target, &File.regular?(Path.join([&1, "bin", "node"])))
          {:ok, Path.join([target, "bin", "npm"])}
      end
    end
  end

  defp node_sum(version, file) do
    with {:ok, text} <- fetch("#{node_dist()}/#{version}/SHASUMS256.txt"),
         [sum] <-
           for(
             line <- String.split(text, "\n"),
             [sum, ^file] <- [String.split(line)],
             do: String.downcase(sum)
           ) do
      {:ok, sum}
    else
      _ ->
        {:error,
         "Codex could not be fetched: nodejs.org has no checksum for Node #{version} here."}
    end
  end

  defp sha256(file) do
    file
    |> File.stream!(65_536)
    |> Enum.reduce(:crypto.hash_init(:sha256), &:crypto.hash_update(&2, &1))
    |> :crypto.hash_final()
    |> Base.encode16(case: :lower)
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
