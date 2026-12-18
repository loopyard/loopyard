defmodule LoopyardRunner.Tools.Claude do
  @behaviour LoopyardRunner.Tools.Installer
  import LoopyardRunner.Tools, except: [install: 2, versions: 1, roll_forward: 1]
  @claude_releases "https://downloads.claude.ai/claude-code-releases"
  defp claude_own, do: Path.join([System.user_home() || "/", ".local/share/claude/versions"])

  def versions do
    own =
      for v <- ls(claude_own()),
          path = Path.join(claude_own(), v),
          File.regular?(path),
          do: {v, path}

    ours =
      for v <- ls(Path.join(dir(), "claude")),
          path = Path.join([dir(), "claude", v, "claude"]),
          File.regular?(path),
          do: {v, path}

    newest_first(ours ++ own)
  end

  # With no version, Anthropic's own installer, as a person would run it: it
  # sets up the `claude` its updater keeps current.
  def install(nil, say) do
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

  # One version, fetched as the installer fetches it and kept as Loopyard's.
  def install(version, say) do
    with :ok <- version?(version),
         {:ok, platform} <- claude_platform(),
         {:ok, sum} <- claude_checksum(version, platform) do
      target = Path.join([dir(), "claude", version])
      part = target <> ".part"
      File.rm_rf!(part)
      File.mkdir_p!(part)
      say.("Fetching Claude Code #{version}.")
      file = Path.join(part, "claude")

      with 0 <-
             run(
               "curl",
               ["-fsSL", "-o", file, "#{@claude_releases}/#{version}/#{platform}/claude"],
               say
             ),
           ^sum <- sha256(file) do
        File.chmod!(file, 0o755)
        File.rm_rf!(target)
        File.rename!(part, target)
        done(say, "Claude Code #{version}", Path.join(target, "claude"))
      else
        _ ->
          File.rm_rf!(part)
          {:error, "Claude Code #{version} could not be fetched, or did not match its checksum."}
      end
    end
  end

  defp claude_platform do
    with {:ok, os, arch} <- os_arch() do
      musl? =
        os == "linux" and
          (File.exists?("/lib/libc.musl-x86_64.so.1") or
             File.exists?("/lib/libc.musl-aarch64.so.1"))

      {:ok, "#{os}-#{arch}#{if musl?, do: "-musl", else: ""}"}
    end
  end

  defp claude_checksum(version, platform) do
    with {json, 0} <-
           System.cmd("curl", ["-fsSL", "#{@claude_releases}/#{version}/manifest.json"],
             stderr_to_stdout: true
           ),
         {:ok, %{"platforms" => %{^platform => %{"checksum" => sum}}}} <- JSON.decode(json) do
      {:ok, String.downcase(sum)}
    else
      _ -> {:error, "Claude Code #{version} is not a release Anthropic has for this machine."}
    end
  end

  defp sha256(file) do
    file
    |> File.stream!(65_536)
    |> Enum.reduce(:crypto.hash_init(:sha256), &:crypto.hash_update(&2, &1))
    |> :crypto.hash_final()
    |> Base.encode16(case: :lower)
  end

  def roll_forward, do: :ok
end
