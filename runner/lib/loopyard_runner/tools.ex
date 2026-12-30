defmodule LoopyardRunner.Tools do
  @moduledoc """
  The coding agents Loopyard runs, and which versions of each are on this
  machine.

  Loopyard keeps every piece of each harness itself. The mothership names
  one version of each for every machine (`{:harness, versions}`, kept by
  `follow/1`): this machine fetches exactly those (`catch_up/1`, through
  each tool's `LoopyardRunner.Tools.Installer`, checked as it checks
  them), and agents run them. While a mothership leads it (`fleet/0`, told
  again at every link and at least daily) the machine looks for no
  release by itself.

  A runner no mothership has led for three days (one linked to a server
  from before this) keeps up by itself, as it always did: once a day at
  most, as an agent starts, each tool's newest release is fetched beside
  the others in the background (`roll_forward/2`), so the next start runs
  it. Either way agents run the newest version in `TOOLS` that has not
  failed on this machine when none is asked for, never the person's own
  install unless nothing could be fetched, and agents already running are
  untouched. A version marked bad here by an older mothership (`mark/3`)
  is passed over (`find/2`) until a newer one arrives. Versions are kept
  side by side and never written over:

    * Claude Code's own updater keeps its builds in
      `~/.local/share/claude/versions/VERSION`; one it has let go, or one it
      never had, is fetched from Anthropic's release server (checked against
      the release's checksum) into `TOOLS/claude/VERSION/claude`.
    * codex-acp (Codex, spoken to over ACP; the npm package
      `@agentclientprotocol/codex-acp`, with Codex inside it) goes in
      `TOOLS/codex-acp/VERSION`, run with the machine's Node or, where there
      is none, one fetched into `TOOLS/node`.

  `TOOLS` is `~/.local/share/loopyard-tools`, one folder whichever runner or
  command put it there. Nothing here changes what the person installed:
  a Claude Code build its updater keeps is linked into `TOOLS` (a hard
  link, no copy, `keep/0`), so the updater letting it go later does not
  take it from an agent pinned to it.

  An install goes into a folder of its own (`part/1`) and is moved into
  place whole, so a download cut short, a full disk or two installs at
  once never leave a version half there. When one cannot be had, the text
  says why in plain words; a program that ends for that reason ends with
  `unavailable/0` (69), so the mothership can tell "this version could
  not be fetched here" from "this version does not work".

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
      prefer_path: false,
      fact: "claude"
    },
    %{
      kind: "codex",
      program: "codex-acp",
      installer: LoopyardRunner.Tools.Codex,
      prefer_path: false,
      fact: nil
    },
    %{
      kind: "gemini",
      program: "agy",
      installer: LoopyardRunner.Tools.Antigravity,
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

  @doc """
  Where Loopyard's own Node is, when it fetched one: the newest of
  `TOOLS/node/VERSION/bin`, or `TOOLS/node/bin` as an earlier Loopyard
  kept a single one.
  """
  def node_bin do
    root = Path.join(dir(), "node")
    named = fleet_version("node")

    case node_dirs(root) do
      [_ | _] = dirs ->
        # The one the mothership names, when it is here; else the newest.
        {_v, name} = Enum.find(dirs, hd(dirs), fn {_v, name} -> name == named end)
        Path.join([root, name, "bin"])

      [] ->
        Path.join(root, "bin")
    end
  end

  @doc false
  # Node's own folders under `root` (`v22.11.0`), newest first: `{version, name}`.
  def node_dirs(root) do
    case File.ls(root) do
      {:ok, names} ->
        for(
          "v" <> v = name <- names,
          version?(v) == :ok,
          File.regular?(Path.join([root, name, "bin", "node"])),
          do: {v, name}
        )
        |> Enum.sort_by(&elem(&1, 0), &(compare(&1, &2) != :lt))

      _ ->
        []
    end
  end

  def versions(name) do
    case program(name) do
      nil -> []
      tool -> tool.installer.versions()
    end
  end

  @doc """
  `{program, version}` when `path` (or what it links to) is a version
  of an agent kept here, else nil.
  """
  def version_of(path) do
    with {:ok, %{inode: inode, major_device: dev}} <- File.stat(path) do
      Enum.find_value(registry(), fn tool ->
        Enum.find_value(tool.installer.versions(), fn {v, p} ->
          match?({:ok, %{inode: ^inode, major_device: ^dev}}, File.stat(p)) && {tool.program, v}
        end)
      end)
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  def installed do
    keep()
    Map.new(registry(), &{&1.program, Map.new(versions(&1.program))})
  end

  @doc "Keep each tool's versions out of reach of its own updater (`keep/0` of each)."
  def keep do
    for tool <- registry(), exported?(tool.installer, :keep), do: tool.installer.keep()
    :ok
  rescue
    _ -> :ok
  end

  defp exported?(module, fun, arity \\ 0),
    do: Code.ensure_loaded?(module) and function_exported?(module, fun, arity)

  @doc """
  The exit status of a program that could not get the agent it was to
  run (not there, and not fetched): not the version's fault.
  """
  def unavailable, do: 69

  @doc "What to add to an agent's environment to run `name` from here."
  def run_env(name) do
    case program(name) do
      %{installer: installer} ->
        if exported?(installer, :run_env), do: installer.run_env(), else: []

      nil ->
        []
    end
  end

  @doc """
  The program for `name` at `version` (nil: the newest that has not failed
  here), or nil when it is not here. With no version, Loopyard's own
  builds come first; the PATH's (the person's own install) only when none
  is here, and not when it is a version marked bad.
  """
  def find(name, version \\ nil)

  def find(name, nil), do: led(name) || newest(name) || path_unless_bad(name)

  def find(name, version), do: Enum.find_value(versions(name), fn {v, p} -> v == version && p end)

  @doc "The newest version of `name` here that has not failed on this machine: `{version, path}` or nil."
  def current(name) do
    bad = bad(name)
    Enum.find(versions(name), fn {v, _} -> v not in bad end)
  end

  defp newest(name), do: with({_, path} <- current(name), do: path)

  # The version the mothership names for every machine, when it is here.
  defp led(name) do
    with v when is_binary(v) <- fleet_version(name), do: find(name, v)
  end

  defp path_unless_bad(name) do
    with path when is_binary(path) <- on_path(name) do
      case version_of(path) do
        {_, v} -> if v in bad(name), do: nil, else: path
        nil -> path
      end
    end
  end

  # --- versions that failed here, and when the newest was looked for ---

  defp state_file(name, file), do: Path.join([dir(), name, file])

  @doc "The versions of `name` (its program) that did not start on this machine."
  def bad(name) do
    case File.read(state_file(name, ".bad")) do
      {:ok, text} -> text |> String.split("\n", trim: true) |> Enum.filter(&(version?(&1) == :ok))
      _ -> []
    end
  end

  @doc """
  Mark `version` of `name` (its program) bad on this machine (`true`), or
  good again (`false`). `find/2` passes over a bad one; a newer version is
  not bad, so agents move on to it when it comes.
  """
  def mark(name, version, bad?) do
    with %{} <- program(name), :ok <- version?(version) do
      now = bad(name)
      list = if bad?, do: Enum.uniq([version | now]), else: List.delete(now, version)
      File.mkdir_p!(Path.dirname(state_file(name, ".bad")))
      File.write!(state_file(name, ".bad"), Enum.join(list, "\n"))
      :ok
    else
      _ -> :error
    end
  rescue
    _ -> :error
  end

  @doc "When the newest release of `name` was last looked for (unix seconds), or nil."
  def checked(name) do
    case File.stat(state_file(name, ".checked"), time: :posix) do
      {:ok, %{mtime: at}} -> at
      _ -> nil
    end
  end

  @doc """
  What this machine has of each tool, for the mothership: "versions"
  (program => version => path), "bad" (program => versions) and "checked"
  (program => unix seconds); "sign_ins" (true: it takes `{:sign_in, …}`, `LoopyardRunner.CodexSignIn`),
  "follows" (true: it takes `{:harness, …}`
  and fetches what it names), "failed" (program => `%{"version",
  "reason"}`, a named version it could not fetch), "runs" (program =>
  version => whether the version the mothership names answered its
  version command here, `runs/0`) and "node" (the Node versions Loopyard
  fetched for its own use, newest first). Said in `acp`
  at hello, and as `tools` after anything changes it.
  """
  def report do
    programs = Enum.map(registry(), & &1.program)

    %{
      "versions" => installed(),
      "bad" => Map.new(programs, &{&1, bad(&1)}),
      "checked" => for(p <- programs, at = checked(p), into: %{}, do: {p, at}),
      "follows" => true,
      "sign_ins" => true,
      "failed" => failed(),
      "runs" => runs(),
      "node" => for({v, _name} <- node_dirs(Path.join(dir(), "node")), do: "v" <> v)
    }
  end

  # --- the versions the mothership names ---

  # How long a mothership's word holds without being said again: it says
  # it at every link and daily, so a runner whose server no longer leads
  # (an older one) keeps up by itself again after this.
  @led_s 3 * 24 * 60 * 60

  defp fleet_file, do: Path.join(dir(), ".fleet.json")

  @doc """
  Keep the versions the mothership names for every machine (`{:harness,
  versions}`: program, or "node", => version). Agents asking for no
  version run them once they are here (`find/2`), and the machine stops
  looking for releases by itself (`roll_forward/2`) while it holds.
  """
  def follow(versions) when is_map(versions) do
    versions = for {k, v} <- versions, is_binary(v), version_or_node?(v), into: %{}, do: {k, v}
    File.mkdir_p!(dir())
    tmp = fleet_file() <> ".#{System.unique_integer([:positive])}"
    File.write!(tmp, JSON.encode!(%{"at" => System.os_time(:second), "versions" => versions}))
    File.rename!(tmp, fleet_file())
    ask_again()
    :ok
  rescue
    _ -> :error
  end

  defp version_or_node?("v" <> v), do: version?(v) == :ok
  defp version_or_node?(v), do: version?(v) == :ok

  @doc """
  The versions the mothership names (program => version), or nil when no
  mothership has said them within #{div(@led_s, 86_400)} days.
  """
  def fleet do
    with {:ok, text} <- File.read(fleet_file()),
         {:ok, %{"at" => at, "versions" => %{} = versions}} when is_integer(at) <-
           JSON.decode(text),
         true <- System.os_time(:second) - at < @led_s do
      versions
    else
      _ -> nil
    end
  end

  @doc "Whether a mothership names the versions here (`fleet/0`)."
  def led?, do: fleet() != nil

  @doc "The version of `name` (a program, or \"node\") the mothership names, or nil."
  def named(name), do: (fleet() || %{})[name]

  defp fleet_version(name), do: named(name)

  defp runs_file, do: Path.join(dir(), ".runs.json")
  # How long a version that did not answer is taken as not running before
  # it is asked again.
  @runs_again_s 600

  @doc """
  Whether each version the mothership names (`fleet/0`) runs here:
  program => version => boolean, for the versions that are here and the
  tools whose installer can ask (`runs?/1`: its version command). The
  proof a machine brought up to date gives that the version is not only
  on its disk. Asked once for a version that answered, and kept; one that
  did not is asked again after ten minutes, or as soon as the mothership
  names its versions again (`follow/1`).
  """
  def runs do
    named = fleet() || %{}
    now = System.os_time(:second)

    kept =
      with {:ok, text} <- File.read(runs_file()),
           {:ok, %{} = kept} <- JSON.decode(text),
           do: kept,
           else: (_ -> %{})

    results =
      for %{program: program, installer: installer} <- registry(),
          v = named[program],
          is_binary(v),
          path = find(program, v),
          is_binary(path),
          exported?(installer, :runs?, 1) do
        key = Enum.join([program, v, path], "@")

        mark =
          case kept[key] do
            true -> true
            at when is_integer(at) and now - at < @runs_again_s -> at
            _ -> if ran?(installer, path), do: true, else: now
          end

        {program, v, key, mark}
      end

    new = Map.new(results, fn {_, _, key, mark} -> {key, mark} end)

    if new != kept do
      File.mkdir_p!(dir())
      File.write!(runs_file(), JSON.encode!(new))
    end

    # Every program that can be asked is named, with nothing under it until
    # its named version is here: so the mothership can tell "not asked yet"
    # from a tool that is never asked.
    asked =
      for %{program: program, installer: installer} <- registry(),
          exported?(installer, :runs?, 1),
          into: %{},
          do: {program, %{}}

    Enum.reduce(results, asked, fn {program, v, _key, mark}, acc ->
      Map.put(acc, program, %{v => mark == true})
    end)
  rescue
    _ -> %{}
  end

  # The mothership named its versions (again): one that did not answer is
  # asked afresh for the next report rather than after ten minutes, so
  # Try again on a machine put right does not wait.
  defp ask_again do
    with {:ok, text} <- File.read(runs_file()),
         {:ok, %{} = kept} <- JSON.decode(text),
         answered = Map.filter(kept, fn {_, mark} -> mark == true end),
         true <- answered != kept do
      File.write!(runs_file(), JSON.encode!(answered))
    end

    :ok
  rescue
    _ -> :ok
  end

  defp ran?(installer, path) do
    installer.runs?(path) == true
  rescue
    _ -> false
  catch
    _, _ -> false
  end

  defp failed_file, do: Path.join(dir(), ".failed.json")

  @doc "The versions the mothership named that could not be fetched here: program => version and reason."
  def failed do
    with {:ok, text} <- File.read(failed_file()),
         {:ok, %{} = failed} <- JSON.decode(text) do
      failed
    else
      _ -> %{}
    end
  end

  defp put_failed(program, nil) do
    write_failed(Map.delete(failed(), program))
  end

  defp put_failed(program, {version, reason}) do
    write_failed(Map.put(failed(), program, %{"version" => version, "reason" => reason}))
  end

  defp write_failed(map) do
    File.mkdir_p!(dir())
    File.write!(failed_file(), JSON.encode!(map))
  rescue
    _ -> :ok
  end

  @doc """
  Fetch each version the mothership names (`fleet/0`) that is not here,
  one at a time, with the tool's own installer, checked as it checks it.
  Only for tools this machine has (a machine without Codex is not given
  it; an agent that needs it installs it as it starts), and Node only
  where Loopyard runs its own. What could not be fetched is kept for the
  report (`failed/0`) and tried again the next time. `done` is called
  once it is over. Answers `:ok`.
  """
  def catch_up(say \\ fn _ -> :ok end) do
    versions = fleet() || %{}

    for %{program: program} = tool <- registry(),
        v = versions[program],
        is_binary(v),
        versions(program) != [],
        find(program, v) == nil do
      case safely(tool, v, say) do
        {:ok, _} -> put_failed(program, nil)
        {:error, text} -> put_failed(program, {v, text})
      end
    end

    with v when is_binary(v) <- versions["node"],
         %{installer: installer} <- program("codex-acp"),
         true <- exported?(installer, :node, 2) do
      case installer.node(v, say) do
        :ok -> put_failed("node", nil)
        {:error, text} -> put_failed("node", {v, text})
      end
    end

    :ok
  end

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

  @doc """
  The program for `name` at `version`, installed first when it is not
  here. With no version, the newest release (`update/2`): what Update on a
  machine's page and `loopyard install NAME` do.
  """
  def ensure(name, version \\ nil, say \\ &IO.puts/1)

  def ensure(name, version, say) do
    case tool(name) do
      nil ->
        unsupported(name)

      tool when is_nil(version) ->
        # The newest: fetched unless it is here already.
        case update(tool, say) do
          :current ->
            case current(tool.program) do
              {v, path} ->
                with {:ok, _} = ok <- done(say, "#{tool.installer.title()} #{v}", path) do
                  say.("Up to date: #{tool.installer.title()} #{v} is the newest.")
                  ok
                end

              nil ->
                safely(tool, nil, say)
            end

          {:ok, path} = ok ->
            case Enum.find(versions(tool.program), fn {_, p} -> p == path end) do
              {v, _} ->
                say.(
                  "Updated to #{tool.installer.title()} #{v}. Agents use it from their next start."
                )

              nil ->
                :ok
            end

            ok

          other ->
            other
        end

      tool ->
        case find(tool.program, version) do
          path when is_binary(path) -> {:ok, path}
          _ -> safely(tool, version, say)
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
      tool -> safely(tool, version, say)
    end
  end

  # A failure the installer did not expect (the disk filling as it
  # writes, a folder it may not write in) is said, not raised.
  defp safely(tool, version, say) do
    tool.installer.install(version, say)
  rescue
    e in [File.Error, File.RenameError, File.CopyError] ->
      {:error, "#{what(tool, version)} could not be installed: #{file_reason(e.reason)}."}

    e ->
      {:error, "#{what(tool, version)} could not be installed: #{Exception.message(e)}"}
  end

  defp what(tool, nil), do: tool.installer.title()
  defp what(tool, version), do: "#{tool.installer.title()} #{version}"

  defp file_reason(:enospc), do: "this machine's disk is full"
  defp file_reason(:eacces), do: "Loopyard may not write in its tools folder"
  defp file_reason(reason), do: :file.format_error(reason) |> to_string()

  @doc """
  Whether there is room for `mb` megabytes in the tools folder: `:ok`, or
  `{:error, text}` saying how much there is.
  """
  def room(mb) do
    File.mkdir_p!(dir())

    case System.cmd("df", ["-Pk", dir()], stderr_to_stdout: true) do
      {out, 0} ->
        with [_head, line | _] <- String.split(out, "\n", trim: true),
             [_fs, _size, _used, free | _] <- String.split(line),
             {kb, ""} <- Integer.parse(free),
             true <- kb < mb * 1024 do
          {:error,
           "This machine's disk is full: #{div(kb, 1024)} MB free, and it needs about #{mb} MB."}
        else
          _ -> :ok
        end

      _ ->
        :ok
    end
  end

  @doc """
  A folder of its own to install into beside `target` (`TARGET.part.N`),
  with any left behind by an install that was stopped an hour or more ago
  taken away first.
  """
  def part(target) do
    parent = Path.dirname(target)
    File.mkdir_p!(parent)
    cutoff = System.os_time(:second) - 3_600

    for name <- File.ls!(parent),
        String.contains?(name, ".part"),
        path = Path.join(parent, name),
        match?({:ok, %{mtime: at}} when at < cutoff, File.stat(path, time: :posix)),
        do: File.rm_rf(path)

    part = "#{target}.part.#{System.unique_integer([:positive])}"
    File.mkdir_p!(part)
    part
  end

  @doc """
  Move a finished install (`part`) into place at `target`. When another
  install of the same version finished first (`ready?` says the one there
  is whole), that one stays and this one is let go; a version is never
  written over.
  """
  def settle(part, target, ready?) do
    cond do
      ready?.(target) ->
        File.rm_rf!(part)

      true ->
        # Only what an earlier install left half done is here.
        File.rm_rf!(target)

        case File.rename(part, target) do
          :ok ->
            :ok

          {:error, _} ->
            if ready?.(target), do: File.rm_rf!(part), else: File.rename!(part, target)
        end
    end

    :ok
  end

  @day_s 24 * 60 * 60

  @doc """
  For a machine no mothership leads (`led?/0`), once a day at most, as an
  agent starts: in the background, the newest release of `name` (and anything it runs on, `refresh/1` of its
  installer) is fetched beside the others, checked as its installer
  checks it, so the next start runs it. Nothing running is touched. A
  release marked bad here is not fetched again. `done` is called when the
  look is over, whatever it found. Answers `:started` or `:fresh`.
  """
  def roll_forward(name, done \\ fn -> :ok end) do
    with true <- Application.get_env(:loopyard_runner, :roll_forward, true),
         false <- led?(),
         %{} = tool <- tool(name),
         false <- fresh?(tool.program) do
      stamp(tool.program)

      Task.start(fn ->
        try do
          update(tool, fn _ -> :ok end)
        after
          done.()
        end
      end)

      :started
    else
      _ -> :fresh
    end
  rescue
    _ -> :fresh
  end

  # When this machine last looked for a newer release of `program`.
  defp stamp(program) do
    stamp = state_file(program, ".checked")
    File.mkdir_p!(Path.dirname(stamp))
    File.touch!(stamp)
  end

  @doc """
  Each tool this machine has, looked at for a newer release once a day at
  most (`roll_forward/2`), whether or not an agent starts: a machine left
  alone still keeps up. A tool it does not have is not installed for it.
  `done` is called with the tool's name after each look.
  """
  def roll_forward_all(done \\ fn _ -> :ok end) do
    for %{program: program} <- registry(), not led?(), current(program) do
      roll_forward(program, fn -> done.(program) end)
    end

    :ok
  end

  defp fresh?(program) do
    case checked(program) do
      at when is_integer(at) -> System.os_time(:second) - at < @day_s
      _ -> false
    end
  end

  @doc """
  Bring `tool` up to date now: its runtime pieces (`refresh/1`), then its
  newest release (`latest/0`) unless that is here already or failed here.
  An installer without `latest/0` installs its newest itself
  (`install(nil, say)`). Answers `{:ok, path}`, `:current` or `{:error, text}`.
  """
  def update(tool, say) do
    stamp(tool.program)
    installer = tool.installer
    if exported?(installer, :refresh, 1), do: installer.refresh(say)

    if exported?(installer, :latest, 0) do
      with {:ok, v} <- installer.latest() do
        cond do
          v in bad(tool.program) -> :current
          find(tool.program, v) -> :current
          true -> safely(tool, v, say)
        end
      end
    else
      safely(tool, nil, say)
    end
  rescue
    e -> {:error, Exception.message(e)}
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

  @doc """
  The system and processor builds are fetched for, as this system's
  profile says (`LoopyardRunner.Systems`): on Apple silicon, Apple silicon
  builds even when the runner itself runs under Rosetta.
  """
  def os_arch do
    case LoopyardRunner.Systems.current().platform() do
      {os, arch} -> {:ok, os, arch}
      nil -> {:error, "Loopyard cannot install agents on this kind of machine."}
    end
  end

  @doc """
  Fetch `url` as text: `{:ok, body}`, `{:error, :missing}` when the server
  has no such thing, or `{:error, :offline}` when it cannot be reached.
  """
  def fetch(url) do
    case System.cmd("curl", ["-fsSL", "--connect-timeout", "20", url], stderr_to_stdout: true) do
      {body, 0} -> {:ok, body}
      {_, 22} -> {:error, :missing}
      _ -> {:error, :offline}
    end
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
