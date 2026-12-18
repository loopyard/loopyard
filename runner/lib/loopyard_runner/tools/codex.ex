defmodule LoopyardRunner.Tools.Codex do
  @behaviour LoopyardRunner.Tools.Installer
  import LoopyardRunner.Tools, except: [install: 2, versions: 1, roll_forward: 1]
  alias LoopyardRunner.OS
  @codex "@agentclientprotocol/codex-acp"
  @node_dist "https://nodejs.org/dist"
  @day_s 24 * 60 * 60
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
        part = target <> ".part"
        File.rm_rf!(part)
        File.mkdir_p!(part)
        say.("Installing Codex (#{@codex} #{version}).")

        args =
          ~w(install --no-audit --no-fund --loglevel=error --prefix) ++
            [part, "#{@codex}@#{version}"]

        case run(npm, args, say, [{"PATH", Path.dirname(npm) <> ":" <> OS.path()}]) do
          0 ->
            File.rm_rf!(target)
            # npm's links in .bin are relative, so the folder moves whole.
            File.rename!(part, target)
            done(say, "Codex #{version}", codex_program(version))

          status ->
            File.rm_rf!(part)
            {:error, "npm could not install Codex (status #{status})."}
        end
      end
    end
  end

  @doc """
  Once a day at most, the newest codex-acp is installed beside the others,
  in the background, so the next agent to start rolls forward onto it.
  """
  def roll_forward do
    stamp = Path.join([dir(), "codex-acp", ".checked"])

    fresh? =
      case File.stat(stamp, time: :posix) do
        {:ok, %{mtime: at}} -> System.os_time(:second) - at < @day_s
        _ -> false
      end

    unless fresh? do
      File.mkdir_p!(Path.dirname(stamp))
      File.touch!(stamp)
      Task.start(fn -> install(nil, fn _ -> :ok end) end)
    end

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

      _ ->
        {:error, "npm has no #{spec}."}
    end
  end

  # The machine's npm, or the one with the Node Loopyard fetches for itself.
  defp npm(say) do
    case on_path("npm") do
      nil -> fetch_node(say)
      npm -> {:ok, npm}
    end
  end

  defp fetch_node(say) do
    with {:ok, os, arch} <- os_arch(),
         {:ok, version} <- node_lts() do
      file = "node-#{version}-#{os}-#{arch}.tar.gz"

      say.(
        "This machine has no Node, which Codex needs. Fetching Node #{version} for Loopyard's own use."
      )

      tmp = Path.join(dir(), "node.part")
      File.rm_rf!(tmp)
      File.mkdir_p!(tmp)
      script = ~s(curl -fsSL "$0" | tar xz -C "$1" --strip-components 1)

      case run("/bin/sh", ["-c", script, "#{@node_dist}/#{version}/#{file}", tmp], say) do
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

  # The newest long-term release.
  defp node_lts do
    with {json, 0} <-
           System.cmd("curl", ["-fsSL", "#{@node_dist}/index.json"], stderr_to_stdout: true),
         {:ok, list} <- JSON.decode(json),
         %{"version" => version} <- Enum.find(list, &(&1["lts"] not in [nil, false])) do
      {:ok, version}
    else
      _ -> {:error, "Could not reach nodejs.org to find Node."}
    end
  end
end
