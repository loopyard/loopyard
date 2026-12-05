defmodule LoopyardRunner.OS do
  @moduledoc """
  The few things the runner asks the operating system: the process tree under
  a pid, signalling pids, the PATH processes start with, and what is installed.
  """

  @doc """
  Every descendant of `root`, by walking parent links. Process groups are not
  enough: a command an agent starts in the background gets its own group.
  """
  @spec descendants(integer()) :: [integer()]
  def descendants(root) when is_integer(root) and root > 1 do
    children = Enum.group_by(table(), fn {_pid, ppid} -> ppid end, fn {pid, _ppid} -> pid end)

    walk([root], children, [])
  end

  def descendants(_), do: []

  defp walk([], _children, acc), do: acc

  defp walk([pid | rest], children, acc) do
    kids = Map.get(children, pid, [])
    walk(kids ++ rest, children, kids ++ acc)
  end

  # `{pid, parent}` for every process that is still running. A zombie (ended,
  # not yet collected) is not running and is left out.
  defp table do
    case System.cmd("ps", ["-axo", "pid=,ppid=,stat="], stderr_to_stdout: true) do
      {out, 0} ->
        for line <- String.split(out, "\n", trim: true),
            [pid, ppid, stat] <- [String.split(line, " ", trim: true)],
            not String.starts_with?(stat, "Z"),
            do: {String.to_integer(pid), String.to_integer(ppid)}

      _ ->
        []
    end
  rescue
    _ -> []
  end

  @doc "Which of `pids` are still running."
  def alive(pids) do
    live = MapSet.new(table(), fn {pid, _} -> pid end)
    Enum.filter(pids, &(&1 > 1 and MapSet.member?(live, &1)))
  end

  @doc "Send `signal` (\"TERM\", \"KILL\") to `pids`. Never raises."
  def signal(_signal, []), do: :ok

  def signal(signal, pids) do
    pids = pids |> Enum.filter(&(is_integer(&1) and &1 > 1)) |> Enum.map(&Integer.to_string/1)
    if pids != [], do: System.cmd("kill", ["-" <> signal | pids], stderr_to_stdout: true)
    :ok
  rescue
    _ -> :ok
  end

  @doc """
  The PATH a process starts with: the runner's own, plus the places a
  per-user install of a coding CLI usually lands. A runner started by launchd
  or systemd has a bare PATH, and `~/.local/bin` is where `claude` lives.
  """
  def path do
    home = System.user_home() || "/"

    extra = [
      Path.join(home, ".local/bin"),
      "/opt/homebrew/bin",
      "/usr/local/bin",
      "/usr/bin",
      "/bin",
      "/usr/sbin",
      "/sbin"
    ]

    (String.split(System.get_env("PATH", ""), ":", trim: true) ++ extra)
    |> Enum.uniq()
    |> Enum.join(":")
  end

  @doc "What this machine is and has, for the hello message. String keys only."
  def facts do
    {family, name} = :os.type()

    %{
      "os" => "#{family}/#{name}",
      "arch" => to_string(:erlang.system_info(:system_architecture)),
      "cores" => :erlang.system_info(:logical_processors_available) |> cores(),
      "hostname" => hostname(),
      "user" => System.get_env("USER") || "",
      "home" => System.user_home() || "",
      "runner" => to_string(Application.spec(:loopyard_runner, :vsn) || "dev"),
      "claude" => version("claude", ["--version"]),
      "codex" => version("codex", ["--version"]),
      "xcode" => version("xcodebuild", ["-version"])
    }
    |> Map.merge(screen())
  end

  # macOS lets a process look at the screen only if the app held responsible
  # for it was allowed to in System Settings. That app is whatever the runner
  # was started from, even when the runner was detached from it (measured).
  # So the runner asks for itself: whether it may, and who would have to be
  # allowed. Asked through osascript, which is on every Mac; nothing here
  # triggers the permission prompt. Other systems have no such question.
  @screen_js """
  ObjC.bindFunction('CGPreflightScreenCaptureAccess', ['bool', []]);
  ObjC.bindFunction('responsibility_get_pid_responsible_for_pid', ['int', ['int']]);
  var me = $.NSProcessInfo.processInfo.processIdentifier;
  ($.CGPreflightScreenCaptureAccess() ? 'yes' : 'no') + ' ' +
    $.responsibility_get_pid_responsible_for_pid(me);
  """

  defp screen do
    with {:unix, :darwin} <- :os.type(),
         {:ok, {out, 0}} <-
           within(3_000, "/usr/bin/osascript", ["-l", "JavaScript", "-e", @screen_js]),
         [allowed, pid] when allowed in ["yes", "no"] <- String.split(out) do
      %{"screen_capture" => allowed == "yes", "screen_capture_app" => app_name(pid)}
    else
      _ -> %{}
    end
  rescue
    _ -> %{}
  end

  # "Terminal" from /System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal;
  # for a program that is not an app, its own name.
  defp app_name(pid) do
    with {:ok, {out, 0}} <- within(3_000, "/bin/ps", ["-o", "comm=", "-p", pid]),
         path when path != "" <- String.trim(out) do
      path
      |> Path.split()
      |> Enum.reverse()
      |> Enum.find(&String.ends_with?(&1, ".app"))
      |> case do
        nil -> Path.basename(path)
        app -> String.replace_suffix(app, ".app", "")
      end
    else
      _ -> nil
    end
  end

  @doc """
  The OS pid of the process at the other end of a connected local (unix)
  socket, as the kernel says it: `{:ok, pid}` or `:error` where this system
  is not one this knows how to ask.
  """
  def peer_pid(socket) do
    option =
      case :os.type() do
        # SOL_LOCAL, LOCAL_PEERPID
        {:unix, :darwin} -> {:raw, 0, 2, 4}
        # SOL_SOCKET, SO_PEERCRED: a struct ucred, the pid first
        {:unix, :linux} -> {:raw, 1, 17, 12}
        _ -> nil
      end

    with true <- option != nil,
         {:ok, [{:raw, _, _, <<pid::native-signed-32, _::binary>>}]} when pid > 0 <-
           :inet.getopts(socket, [option]) do
      {:ok, pid}
    else
      _ -> :error
    end
  end

  @doc """
  What listens on TCP `port` on this machine, as `lsof` says: "pid" and
  "command" (the program's name, never its arguments, which can hold
  secrets). An empty map when nothing does or it cannot be told.
  """
  def listener(port) when is_integer(port) do
    with exe when is_binary(exe) <- find("lsof"),
         {:ok, {out, _status}} <-
           within(3_000, exe, ["-w", "-nP", "-iTCP:#{port}", "-sTCP:LISTEN", "-Fpc", "+c", "0"]),
         # Field lines only: "p<pid>", then "c<command>". Anything else lsof
         # says (a warning about a mounted disk) is passed over.
         ["p" <> pid, "c" <> command | _] <-
           out |> String.split("\n", trim: true) |> Enum.drop_while(&(not (&1 =~ ~r/\Ap\d+\z/))),
         {pid, ""} <- Integer.parse(pid) do
      %{"pid" => pid, "command" => String.slice(command, 0, 80)}
    else
      _ -> %{}
    end
  end

  defp find(cmd) do
    path()
    |> String.split(":", trim: true)
    |> Enum.map(&Path.join(&1, cmd))
    |> Enum.find(&File.regular?/1)
  end

  defp within(ms, exe, args) do
    task = Task.async(fn -> System.cmd(exe, args, stderr_to_stdout: true) end)
    Task.yield(task, ms) || Task.shutdown(task, :brutal_kill)
  end

  defp cores(n) when is_integer(n), do: n
  defp cores(_unknown), do: :erlang.system_info(:schedulers_online)

  defp hostname do
    case :inet.gethostname() do
      {:ok, name} -> to_string(name)
      _ -> ""
    end
  end

  # The first line a tool prints for its version, or nil when it isn't there.
  defp version(cmd, args) do
    exe =
      path()
      |> String.split(":", trim: true)
      |> Enum.map(&Path.join(&1, cmd))
      |> Enum.find(&File.regular?/1)

    if exe do
      task =
        Task.async(fn ->
          System.cmd(exe, args, stderr_to_stdout: true, env: [{"PATH", path()}])
        end)

      case Task.yield(task, 8_000) || Task.shutdown(task, :brutal_kill) do
        {:ok, {out, 0}} -> out |> String.split("\n", trim: true) |> List.first()
        _ -> nil
      end
    end
  rescue
    _ -> nil
  end

  @doc "Load averages and the runner's own memory, for vitals. String keys only."
  def load do
    %{"load" => loadavg(), "runner_memory" => :erlang.memory(:total)}
  end

  @doc """
  What each process tree under `roots` takes now, from one `ps`: by root pid,
  `rss_kb` (the root alone), `tree_rss_kb` and `tree_cpu` (the root and every
  descendant, summed) and `tree_procs` (how many processes that is). Memory
  shared between processes is counted in each, so a sum can run high. CPU is
  what `ps` says: a recent average on macOS, the average since the process
  started on Linux. A root that is not running is left out.
  """
  def usage([]), do: %{}

  def usage(roots) do
    rows = usage_table()
    own = Map.new(rows, fn {pid, _ppid, rss, cpu} -> {pid, {rss, cpu}} end)
    children = Enum.group_by(rows, &elem(&1, 1), &elem(&1, 0))

    for root <- roots, is_integer(root), root > 1, Map.has_key?(own, root), into: %{} do
      tree = [root | walk([root], children, [])]

      {rss, cpu} =
        Enum.reduce(tree, {0, 0.0}, fn pid, {rss, cpu} ->
          {r, c} = Map.get(own, pid, {0, 0.0})
          {rss + r, cpu + c}
        end)

      {root,
       %{
         "rss_kb" => elem(own[root], 0),
         "tree_rss_kb" => rss,
         "tree_cpu" => Float.round(cpu, 1),
         "tree_procs" => length(tree)
       }}
    end
  end

  # `{pid, parent, rss in kB, cpu %}` for every process still running.
  defp usage_table do
    args = ["-axo", "pid=,ppid=,rss=,pcpu=,stat="]

    case System.cmd("ps", args, stderr_to_stdout: true, env: [{"LC_ALL", "C"}]) do
      {out, 0} ->
        for line <- String.split(out, "\n", trim: true),
            [pid, ppid, rss, cpu, stat | _] <- [String.split(line, " ", trim: true)],
            not String.starts_with?(stat, "Z"),
            {pid, ""} <- [Integer.parse(pid)],
            {ppid, ""} <- [Integer.parse(ppid)],
            {rss, ""} <- [Integer.parse(rss)],
            do: {pid, ppid, rss, to_float(cpu)}

      _ ->
        []
    end
  rescue
    _ -> []
  end

  @doc """
  The machine's memory: `mem_total_kb` and `mem_used_kb`, or nothing when the
  system will not say. Used is what programs hold and cannot give back at
  once: on Linux all but what is available, on macOS app memory, wired and
  compressed, as Activity Monitor counts it.
  """
  def memory do
    case File.read("/proc/meminfo") do
      {:ok, text} -> meminfo(text)
      _ -> darwin_memory()
    end
  rescue
    _ -> %{}
  end

  defp meminfo(text) do
    kb =
      for line <- String.split(text, "\n", trim: true),
          [key, value | _] <- [String.split(line, [":", " "], trim: true)],
          {n, ""} <- [Integer.parse(value)],
          into: %{},
          do: {key, n}

    case kb do
      %{"MemTotal" => total, "MemAvailable" => free} ->
        %{"mem_total_kb" => total, "mem_used_kb" => total - free}

      _ ->
        %{}
    end
  end

  defp darwin_memory do
    with {:unix, :darwin} <- :os.type(),
         {total, 0} <- System.cmd("sysctl", ["-n", "hw.memsize"], stderr_to_stdout: true),
         {total, _} <- Integer.parse(String.trim(total)),
         {stat, 0} <- System.cmd("vm_stat", [], stderr_to_stdout: true),
         [_, size] <- Regex.run(~r/page size of (\d+) bytes/, stat) do
      pages =
        for [_, key, n] <- Regex.scan(~r/^"?([^:"]+)"?:\s+(\d+)\.?$/m, stat),
            into: %{},
            do: {key, String.to_integer(n)}

      app =
        case pages do
          %{"Anonymous pages" => anon} -> anon - Map.get(pages, "Pages purgeable", 0)
          _ -> Map.get(pages, "Pages active", 0)
        end

      used =
        app + Map.get(pages, "Pages wired down", 0) +
          Map.get(pages, "Pages occupied by compressor", 0)

      %{
        "mem_total_kb" => div(total, 1024),
        "mem_used_kb" => div(used * String.to_integer(size), 1024)
      }
    else
      _ -> %{}
    end
  end

  defp loadavg do
    case File.read("/proc/loadavg") do
      {:ok, text} ->
        text |> String.split(" ", trim: true) |> Enum.take(3) |> Enum.map(&to_float/1)

      _ ->
        case System.cmd("sysctl", ["-n", "vm.loadavg"], stderr_to_stdout: true) do
          {out, 0} ->
            out
            |> String.replace(["{", "}"], "")
            |> String.split(" ", trim: true)
            |> Enum.take(3)
            |> Enum.map(&to_float/1)

          _ ->
            []
        end
    end
  rescue
    _ -> []
  end

  defp to_float(text) do
    case Float.parse(text) do
      {f, _} -> f
      :error -> 0.0
    end
  end
end
