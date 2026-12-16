defmodule LoopyardRunner.Tools do
  @moduledoc """
  The coding agents Loopyard runs, and which versions of each are on this
  machine.

  Agents roll forward: Claude Code updates itself, and the newest codex-acp
  is installed beside the others once a day as agents start. A version that
  turns out to break is rolled back from by running an earlier one, so
  versions are kept side by side and never written over:

    * Claude Code's own updater keeps its builds in
      `~/.local/share/claude/versions/VERSION`; one it has let go, or one it
      never had, is fetched from Anthropic's release server (checked against
      the release's checksum) into `TOOLS/claude/VERSION/claude`.
    * codex-acp (Codex, spoken to over ACP; the npm package
      `@agentclientprotocol/codex-acp`, with Codex inside it) goes in
      `TOOLS/codex-acp/VERSION`, run with the machine's Node or, where there
      is none, one fetched into `TOOLS/node`.

  `TOOLS` is `~/.local/share/loopyard-tools`, one folder whichever runner or
  command put it there. Nothing here touches what the person installed.
  """

  alias LoopyardRunner.OS

  @codex "@agentclientprotocol/codex-acp"
  @claude_releases "https://downloads.claude.ai/claude-code-releases"
  @node_dist "https://nodejs.org/dist"
  @day_s 24 * 60 * 60

  def dir,
    do:
      Application.get_env(:loopyard_runner, :tools_dir) ||
        Path.join(System.user_home() || System.tmp_dir!(), ".local/share/loopyard-tools")

  @doc "Where Loopyard's own Node is, when it fetched one."
  def node_bin, do: Path.join([dir(), "node", "bin"])

  defp claude_own, do: Path.join([System.user_home() || "/", ".local/share/claude/versions"])

  # --- what is here ---

  @doc "Each version of `name` (`claude`, `codex-acp`) here: version => program, newest first."
  def versions("claude") do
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

  def versions("codex-acp") do
    newest_first(
      for v <- ls(Path.join(dir(), "codex-acp")),
          path = codex_program(v),
          File.exists?(path),
          do: {v, path}
    )
  end

  def versions(_), do: []

  @doc "What the runner says it has, for its facts: name => %{version => program}."
  def installed, do: Map.new(["claude", "codex-acp"], &{&1, Map.new(versions(&1))})

  @doc """
  The program for `name` at `version` (nil: the newest), or nil when it is
  not here. Claude Code with no version is whatever `claude` is on the PATH:
  the one its updater keeps current.
  """
  def find(name, version \\ nil)
  def find("claude", nil), do: on_path("claude") || newest("claude")
  def find(name, nil), do: newest(name) || on_path(name)
  def find(name, version), do: Enum.find_value(versions(name), fn {v, p} -> v == version && p end)

  defp newest(name), do: with([{_, path} | _] <- versions(name), do: path, else: (_ -> nil))

  defp on_path(name) do
    OS.path()
    |> String.split(":", trim: true)
    |> Enum.map(&Path.join(&1, name))
    |> Enum.find(&File.regular?/1)
  end

  defp codex_program(version),
    do: Path.join([dir(), "codex-acp", version, "node_modules", ".bin", "codex-acp"])

  # --- the command ---

  @doc """
  `loopyard install NAME[@VERSION] [--print-path]`, and `loopyard runner
  install-agent …`, which the mothership starts on a machine. NAME is
  `claude` or `codex`; with no version, the newest. With `--print-path`
  the progress goes to stderr and only the program's path to stdout, for a
  script that runs it next. Answers the exit status.
  """
  def main(args) do
    case OptionParser.parse(args, strict: [print_path: :boolean]) do
      {opts, [spec], []} ->
        {name, version} = parse(spec)

        say =
          if opts[:print_path],
            do: &IO.puts(:stderr, &1),
            else: &IO.puts/1

        case ensure(name, version, say) do
          {:ok, path} ->
            if opts[:print_path], do: IO.puts(path)
            0

          {:error, text} ->
            say.(text)
            1
        end

      _ ->
        IO.puts(:stderr, "Usage: loopyard install claude|codex[@VERSION]")
        1
    end
  end

  defp parse(spec) do
    case String.split(spec, "@", parts: 2) do
      [name, v] when v not in ["", "latest"] -> {name, v}
      [name | _] -> {name, nil}
    end
  end

  @doc "What can be installed, by the name a person types."
  def names, do: ["claude", "codex"]

  @doc "The program for `name` at `version`, installed first when it is not here."
  def ensure(name, version \\ nil, say \\ &IO.puts/1)
  def ensure("codex", version, say), do: ensure("codex-acp", version, say)

  def ensure(name, version, say) when name in ["claude", "codex-acp"] do
    case version && find(name, version) do
      path when is_binary(path) -> {:ok, path}
      _ -> install(name, version, say)
    end
  end

  def ensure(name, _version, _say),
    do: {:error, "Loopyard does not install #{name}. It installs: #{Enum.join(names(), ", ")}."}

  @doc """
  Install `name` at `version` (nil: the newest), beside any other versions.
  Says each step on `say`. Answers `{:ok, program}` or `{:error, text}`.
  """
  def install(name, version \\ nil, say \\ &IO.puts/1)
  def install("codex", version, say), do: install("codex-acp", version, say)

  # With no version, Anthropic's own installer, as a person would run it: it
  # sets up the `claude` its updater keeps current.
  def install("claude", nil, say) do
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
  def install("claude", version, say) do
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

  def install("codex-acp", version, say) do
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

  def install(name, _version, _say),
    do: {:error, "Loopyard does not install #{name}. It installs: #{Enum.join(names(), ", ")}."}

  @doc """
  Once a day at most, the newest codex-acp is installed beside the others,
  in the background, so the next agent to start rolls forward onto it.
  """
  def roll_forward("codex-acp") do
    stamp = Path.join([dir(), "codex-acp", ".checked"])

    fresh? =
      case File.stat(stamp, time: :posix) do
        {:ok, %{mtime: at}} -> System.os_time(:second) - at < @day_s
        _ -> false
      end

    unless fresh? do
      File.mkdir_p!(Path.dirname(stamp))
      File.touch!(stamp)
      Task.start(fn -> install("codex-acp", nil, fn _ -> :ok end) end)
    end

    :ok
  end

  def roll_forward(_name), do: :ok

  defp done(say, what, path) do
    if File.exists?(path) do
      say.("#{what} is installed: #{path}")
      {:ok, path}
    else
      {:error, "#{what} did not install: #{path} is not there."}
    end
  end

  # --- Claude's releases ---

  defp version?(v),
    do:
      if(v =~ ~r/\A\d+\.\d+\.\d+(-[\w.]+)?\z/, do: :ok, else: {:error, "#{v} is not a version."})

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

  defp os_arch do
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
      do: {:ok, os, arch},
      else: {:error, "Loopyard cannot install agents on this kind of machine."}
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

  # --- helpers ---

  defp ls(path) do
    case File.ls(path) do
      {:ok, names} -> Enum.filter(names, &(version?(&1) == :ok))
      _ -> []
    end
  end

  defp newest_first(pairs),
    do:
      pairs |> Enum.uniq_by(&elem(&1, 0)) |> Enum.sort_by(&elem(&1, 0), &(compare(&1, &2) != :lt))

  @doc "Two versions compared: `:gt`, `:eq` or `:lt`."
  def compare(a, b) do
    case {Version.parse(a), Version.parse(b)} do
      {{:ok, a}, {:ok, b}} -> Version.compare(a, b)
      _ -> if(a >= b, do: :gt, else: :lt)
    end
  end

  # A command whose output is said a line at a time, as it comes.
  defp run(cmd, args, say, env \\ []) do
    exe = if String.contains?(cmd, "/"), do: cmd, else: on_path(cmd) || cmd

    port =
      Port.open({:spawn_executable, String.to_charlist(exe)}, [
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
          [partial, chunk]
          |> IO.iodata_to_binary()
          |> String.replace(~r/\e\[[0-9;]*[A-Za-z]/, "")

        if String.trim(line) != "", do: say.(line)
        collect(port, say, [])

      {^port, {:exit_status, status}} ->
        status
    end
  end
end
