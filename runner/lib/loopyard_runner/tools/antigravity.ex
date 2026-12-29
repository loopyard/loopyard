defmodule LoopyardRunner.Tools.Antigravity do
  @moduledoc """
  Google's Antigravity CLI (`agy`), which runs Gemini agents. Google's own
  list names only the newest release, with its SHA-512; any other version is
  the same file from the releases of Google's repository on GitHub, which
  names no checksum. On a Mac either must carry Google's signature.
  """
  @behaviour LoopyardRunner.Tools.Installer
  import LoopyardRunner.Tools, except: [install: 2, versions: 1, keep: 0]

  # 120 MB to fetch, 320 MB unpacked.
  @room_mb 700
  @keep 3
  @team "EQHXZ8M8AV"

  defp manifests,
    do:
      Application.get_env(
        :loopyard_runner,
        :antigravity_manifests,
        "https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests"
      )

  defp releases,
    do:
      Application.get_env(
        :loopyard_runner,
        :antigravity_releases,
        "https://github.com/google-antigravity/antigravity-cli/releases/download"
      )

  @impl true
  def title, do: "Antigravity"

  defp program_at(version), do: Path.join([dir(), "agy", version, "agy"])

  @impl true
  def versions do
    newest_first(
      for v <- ls(Path.join(dir(), "agy")),
          path = program_at(v),
          File.regular?(path),
          do: {v, path}
    )
  end

  @impl true
  def release do
    with {:ok, %{version: v}} <- newest(), do: {:ok, v}
  end

  @impl true
  def latest, do: release()

  @impl true
  def install(nil, say) do
    with {:ok, %{version: v}} <- newest(), do: install(v, say)
  end

  def install(version, say) do
    cond do
      version?(version) != :ok ->
        version?(version)

      File.regular?(program_at(version)) ->
        {:ok, program_at(version)}

      true ->
        with {:ok, from} <- source(version), :ok <- room(@room_mb), do: get(version, from, say)
    end
  end

  @impl true
  def keep do
    named = LoopyardRunner.Tools.named("agy")

    for {v, path} <- Enum.drop(versions(), @keep), v != named, do: File.rm_rf(Path.dirname(path))
    :ok
  end

  @impl true
  def runs?(path),
    do:
      match?(
        {:ok, {_out, 0}},
        LoopyardRunner.OS.Probe.run(path, ["--version"], 15_000, [
          {"AGY_CLI_DISABLE_AUTO_UPDATE", "1"}
        ])
      )

  defp newest do
    with {:ok, os, arch} <- os_arch(),
         :ok <- glibc(os),
         arch = if(arch == "x64", do: "amd64", else: arch),
         {:ok, json} <- fetch("#{manifests()}/#{os}_#{arch}.json"),
         {:ok, %{"version" => v, "url" => url, "sha512" => sum}} <- JSON.decode(json),
         :ok <- version?(v) do
      {:ok, %{version: v, url: url, sum: String.downcase(sum)}}
    else
      {:error, text} when is_binary(text) ->
        {:error, text}

      _ ->
        {:error, "Antigravity could not be looked for: Google's release server did not answer."}
    end
  end

  defp source(version) do
    case newest() do
      {:ok, %{version: ^version} = newest} ->
        {:ok, newest}

      _ ->
        with {:ok, os, arch} <- os_arch(), :ok <- glibc(os) do
          os = if os == "darwin", do: "mac", else: os
          {:ok, %{url: "#{releases()}/#{version}/agy_cli_#{os}_#{arch}.tar.gz", sum: nil}}
        end
    end
  end

  defp get(version, %{url: url, sum: sum}, say) do
    target = Path.join([dir(), "agy", version])
    part = part(target)
    tarball = Path.join(part, "agy.tar.gz")
    file = Path.join(part, "agy")
    say.("Fetching Antigravity #{version}.")

    result =
      with 0 <- run("curl", ["-fsSL", "--connect-timeout", "20", "-o", tarball, url], say),
           true <- (is_nil(sum) or sha512(tarball) == sum) || :changed,
           0 <- run("tar", ["xzf", tarball, "-C", part, "antigravity"], say) |> unpacked(),
           :ok <- File.rename(Path.join(part, "antigravity"), file),
           true <- signed?(file) || :changed do
        :ok
      end

    if result == :ok do
      File.rm!(tarball)
      File.chmod!(file, 0o755)
      settle(part, target, &File.regular?(Path.join(&1, "agy")))
      done(say, "Antigravity #{version}", Path.join(target, "agy"))
    else
      File.rm_rf!(part)
      {:error, why(version, result)}
    end
  end

  defp unpacked(0), do: 0
  defp unpacked(_), do: :unpack

  defp why(v, :changed),
    do:
      "Antigravity #{v} came down incomplete or changed (it did not match what Google published), so it was not kept."

  defp why(v, 22), do: "Antigravity #{v} is not a release Google has for this machine."
  defp why(v, 23), do: "Antigravity #{v} could not be fetched: this machine's disk is full."

  defp why(v, n) when is_integer(n),
    do: "Antigravity #{v} could not be fetched: Google's release server could not be reached."

  defp why(v, _), do: "Antigravity #{v} could not be unpacked."

  defp signed?(file) do
    with true <- Application.get_env(:loopyard_runner, :antigravity_signed, true),
         {:ok, "darwin", _} <- os_arch() do
      rule = "anchor apple generic and certificate leaf[subject.OU] = \"#{@team}\""

      match?(
        {_, 0},
        System.cmd("/usr/bin/codesign", ["--verify", "--strict", "-R=" <> rule, file],
          stderr_to_stdout: true
        )
      )
    else
      _ -> true
    end
  end

  defp glibc("linux") do
    if Path.wildcard("/lib/libc.musl-*.so.1") == [],
      do: :ok,
      else: {:error, "Antigravity does not run on this kind of Linux (it needs glibc)."}
  end

  defp glibc(_), do: :ok

  defp sha512(file) do
    file
    |> File.stream!(65_536)
    |> Enum.reduce(:crypto.hash_init(:sha512), &:crypto.hash_update(&2, &1))
    |> :crypto.hash_final()
    |> Base.encode16(case: :lower)
  end
end
