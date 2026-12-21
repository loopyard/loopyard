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

  A process started with one of these programs on a machine that has none
  installs it first (`LoopyardRunner.Proc`), with the same installer as
  `loopyard install NAME`.
  """

  alias LoopyardRunner.OS

  @tools [
    %{
      kind: "claude",
      program: "claude",
      installer: LoopyardRunner.Tools.Claude,
      prefer_path: true,
      fact: "claude"
    },
    %{
      kind: "codex",
      program: "codex-acp",
      installer: LoopyardRunner.Tools.Codex,
      prefer_path: false,
      fact: nil
    }
  ]
  @doc """
  Every tool this runner installs, each with its `installer`
  (`LoopyardRunner.Tools.Installer`). A harness names its tool by `kind`
  (its registration's `install`). `:tools` in the runner's environment
  replaces the list, for a test's fake installer.
  """
  def registry, do: Application.get_env(:loopyard_runner, :tools, @tools)
  def tool(name), do: Enum.find(registry(), &(&1.kind == name or &1.program == name))

  @doc "The tool whose program is `name` (a bare name, as a process is started with), or nil."
  def program(name), do: Enum.find(registry(), &(&1.program == name))

  def dir,
    do:
      Application.get_env(:loopyard_runner, :tools_dir) ||
        Path.join(System.user_home() || System.tmp_dir!(), ".local/share/loopyard-tools")

  @doc "Where Loopyard's own Node is, when it fetched one."
  def node_bin, do: Path.join([dir(), "node", "bin"])

  def versions(name) do
    case program(name) do
      nil -> []
      tool -> tool.installer.versions()
    end
  end

  def installed, do: Map.new(registry(), &{&1.program, Map.new(versions(&1.program))})

  @doc """
  The program for `name` at `version` (nil: the newest), or nil when it is
  not here. Claude Code with no version is whatever `claude` is on the PATH:
  the one its updater keeps current.
  """
  def find(name, version \\ nil)

  def find(name, nil) do
    if match?(%{prefer_path: true}, program(name)),
      do: on_path(name) || newest(name),
      else: newest(name) || on_path(name)
  end

  def find(name, version), do: Enum.find_value(versions(name), fn {v, p} -> v == version && p end)

  defp newest(name), do: with([{_, path} | _] <- versions(name), do: path, else: (_ -> nil))

  def on_path(name) do
    OS.path()
    |> String.split(":", trim: true)
    |> Enum.map(&Path.join(&1, name))
    |> Enum.find(&File.regular?/1)
  end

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
        IO.puts(:stderr, "Usage: loopyard install #{Enum.join(names(), "|")}[@VERSION]")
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
  def names, do: Enum.map(registry(), & &1.kind)

  @doc "The program for `name` at `version`, installed first when it is not here."
  def ensure(name, version \\ nil, say \\ &IO.puts/1)

  def ensure(name, version, say) do
    case tool(name) do
      nil ->
        unsupported(name)

      tool ->
        case version && find(tool.program, version) do
          path when is_binary(path) -> {:ok, path}
          _ -> tool.installer.install(version, say)
        end
    end
  end

  @doc """
  Install `name` at `version` (nil: the newest), beside any other versions.
  Says each step on `say`. Answers `{:ok, program}` or `{:error, text}`.
  """
  def install(name, version \\ nil, say \\ &IO.puts/1)

  def install(name, version, say) do
    case tool(name) do
      nil -> unsupported(name)
      tool -> tool.installer.install(version, say)
    end
  end

  def roll_forward(name) do
    case tool(name) do
      nil -> :ok
      tool -> tool.installer.roll_forward()
    end
  end

  defp unsupported(name),
    do: {:error, "Loopyard does not install #{name}. It installs: #{Enum.join(names(), ", ")}."}

  def done(say, what, path) do
    if File.exists?(path) do
      say.("#{what} is installed: #{path}")
      {:ok, path}
    else
      {:error, "#{what} did not install: #{path} is not there."}
    end
  end

  def version?(v),
    do:
      if(v =~ ~r/\A\d+\.\d+\.\d+(-[\w.]+)?\z/, do: :ok, else: {:error, "#{v} is not a version."})

  def os_arch do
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

  # --- helpers ---

  def ls(path) do
    case File.ls(path) do
      {:ok, names} -> Enum.filter(names, &(version?(&1) == :ok))
      _ -> []
    end
  end

  def newest_first(pairs),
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
  def run(cmd, args, say, env \\ []) do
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
