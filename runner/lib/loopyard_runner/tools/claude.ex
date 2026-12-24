defmodule LoopyardRunner.Tools.Claude do
  @behaviour LoopyardRunner.Tools.Installer
  import LoopyardRunner.Tools, except: [install: 2, versions: 1, keep: 0]

  defp releases,
    do:
      Application.get_env(
        :loopyard_runner,
        :claude_releases,
        "https://downloads.claude.ai/claude-code-releases"
      )

  # Where Claude Code's own updater keeps its builds.
  defp claude_own,
    do:
      Application.get_env(:loopyard_runner, :claude_versions_dir) ||
        Path.join([System.user_home() || "/", ".local/share/claude/versions"])

  # A build is about 200 MB; room for it and a little more is asked.
  @room_mb 400
  # Builds kept only by Loopyard (its updater has let them go): the newest
  # few, beside any it still has too, which cost nothing.
  @keep_alone 3

  def title, do: "Claude Code"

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

  # With no version, the newest release, fetched as Anthropic's installer
  # fetches it (its `latest`, then that version's checksummed build) and
  # kept as Loopyard's own. The person's own `claude` is never touched.
  def install(nil, say) do
    with {:ok, version} <- latest(), do: install(version, say)
  end

  # One version, fetched as the installer fetches it and kept as Loopyard's.
  def install(version, say) do
    with :ok <- version?(version),
         {:ok, platform} <- claude_platform(),
         {:ok, sum} <- claude_checksum(version, platform),
         :ok <- room(@room_mb),
         do: fetch_version(version, platform, sum, say)
  end

  @doc "The newest release, as Anthropic's installer learns it (`RELEASES/latest`)."
  def release, do: latest()

  @doc "The same as `release/0`."
  def latest do
    case fetch("#{releases()}/latest") do
      {:ok, body} ->
        v = String.trim(body)

        if version?(v) == :ok,
          do: {:ok, v},
          else: {:error, "Anthropic's release server did not say which Claude Code is newest."}

      _ ->
        {:error,
         "Claude Code could not be fetched: Anthropic's release server could not be reached."}
    end
  end

  defp fetch_version(version, platform, sum, say) do
    target = Path.join([dir(), "claude", version])
    part = part(target)
    say.("Fetching Claude Code #{version}.")
    file = Path.join(part, "claude")

    fetched =
      run(
        "curl",
        [
          "-fsSL",
          "--connect-timeout",
          "20",
          "-o",
          file,
          "#{releases()}/#{version}/#{platform}/claude"
        ],
        say
      )

    cond do
      fetched != 0 ->
        File.rm_rf!(part)

        {:error,
         "Claude Code #{version} could not be fetched: #{curl_reason(fetched)}. Nothing was changed."}

      sha256(file) != sum ->
        File.rm_rf!(part)

        {:error,
         "Claude Code #{version} came down incomplete or changed (its checksum did not match), so it was not kept."}

      true ->
        File.chmod!(file, 0o755)
        settle(part, target, &File.regular?(Path.join(&1, "claude")))
        done(say, "Claude Code #{version}", Path.join(target, "claude"))
    end
  end

  defp curl_reason(status) when status in [6, 7, 28, 35, 56],
    do: "Anthropic's release server could not be reached"

  defp curl_reason(23), do: "this machine's disk is full"
  defp curl_reason(18), do: "the download was cut short"
  defp curl_reason(22), do: "Anthropic's release server does not have it"
  defp curl_reason(status), do: "the download stopped (curl #{status})"

  @doc "Whether the Claude Code at `path` runs here: `claude --version` answers."
  def runs?(path),
    do: match?({:ok, {_out, 0}}, LoopyardRunner.OS.Probe.run(path, ["--version"], 15_000))

  @doc """
  Each build Claude Code's updater keeps is linked into Loopyard's own
  folder (a hard link: the same file, no copy, where both are on one
  disk), so its updater letting it go does not take it from an agent
  pinned there. Of the ones only Loopyard still has, the newest
  #{@keep_alone} stay.
  """
  def keep do
    for v <- ls(claude_own()),
        from = Path.join(claude_own(), v),
        File.regular?(from),
        target = Path.join([dir(), "claude", v]),
        not File.regular?(Path.join(target, "claude")) do
      part = part(target)

      case File.ln(from, Path.join(part, "claude")) do
        :ok -> settle(part, target, &File.regular?(Path.join(&1, "claude")))
        # Another disk: it is fetched again if it is ever needed.
        {:error, _} -> File.rm_rf(part)
      end
    end

    alone =
      for v <- ls(Path.join(dir(), "claude")),
          path = Path.join([dir(), "claude", v, "claude"]),
          match?({:ok, %{links: 1}}, File.stat(path)),
          do: {v, Path.join(dir(), "claude") |> Path.join(v)}

    for {_v, folder} <- alone |> newest_first() |> Enum.drop(@keep_alone), do: File.rm_rf(folder)
    :ok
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
    with {:ok, json} <- fetch("#{releases()}/#{version}/manifest.json"),
         {:ok, %{"platforms" => %{^platform => %{"checksum" => sum}}}} <- JSON.decode(json) do
      {:ok, String.downcase(sum)}
    else
      {:error, :offline} ->
        {:error,
         "Claude Code #{version} could not be fetched: Anthropic's release server could not be reached."}

      _ ->
        {:error, "Claude Code #{version} is not a release Anthropic has for this machine."}
    end
  end

  defp sha256(file) do
    file
    |> File.stream!(65_536)
    |> Enum.reduce(:crypto.hash_init(:sha256), &:crypto.hash_update(&2, &1))
    |> :crypto.hash_final()
    |> Base.encode16(case: :lower)
  end
end
