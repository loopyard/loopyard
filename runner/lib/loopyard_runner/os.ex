defmodule LoopyardRunner.OS do
  @moduledoc """
  The few things the runner asks the operating system: the process tree under
  a pid, signalling pids, the PATH processes start with, and what is installed.
  """

  alias LoopyardRunner.OS.Probe

  # Leave time for a process to answer a two-second runner query. A
  # missing or incomplete listing is never proof of ownership or exit.
  @tree_timeout 1_500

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
  defp table, do: table("ps", @tree_timeout)

  defp table(exe, timeout) do
    case Probe.run(exe, ["-axo", "pid=,ppid=,stat="], timeout) do
      {:ok, {out, 0}} ->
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

  @doc false
  def tree_snapshot(exe \\ "ps", timeout \\ @tree_timeout) do
    case table(exe, timeout) do
      [] -> :unavailable
      rows -> {MapSet.new(rows, &elem(&1, 0)), Enum.group_by(rows, &elem(&1, 1), &elem(&1, 0))}
    end
  end

  @doc false
  def branch(:unavailable, _, _), do: :unavailable

  def branch({live, _} = snapshot, root, known) do
    if root > 1 and MapSet.member?(live, root),
      do: {:running, remaining(snapshot, root, known)},
      else: :gone
  end

  # On exit, children may already have been reparented. Keep those we saw
  # while the root was alive, but take only one fresh system-wide listing.
  @doc false
  def remaining(:unavailable, _root, _known), do: []

  def remaining({live, children}, root, known) when root > 1 and is_integer(root) do
    retained = Enum.filter(known, &(&1 > 1 and MapSet.member?(live, &1)))
    Enum.uniq(walk([root], children, []) ++ retained)
  end

  def remaining(_, _, _), do: []

  @doc "Which of `pids` are still running."
  def alive([]), do: []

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

    # The Node Loopyard fetched for the agents it installs, last: the
    # machine's own comes first.
    own =
      if File.dir?(LoopyardRunner.Tools.node_bin()),
        do: [LoopyardRunner.Tools.node_bin()],
        else: []

    (String.split(System.get_env("PATH", ""), ":", trim: true) ++ extra ++ own)
    |> Enum.reject(&own_runtime?/1)
    |> Enum.uniq()
    |> Enum.join(":")
  end

  # Erlang puts its own `bin` folders first on the PATH of everything it
  # starts. In the packed program that is Loopyard's private runtime, which
  # an agent must never find as `erl`: a project there gets the machine's
  # own Erlang, or none. From a checkout the runtime is the machine's own
  # and stays.
  defp own_runtime?(entry) do
    System.get_env("LOOPYARD_BUILD") != nil and under?(entry, to_string(:code.root_dir()))
  end

  defp under?(entry, root), do: entry == root or String.starts_with?(entry, root <> "/")

  @doc "What this machine is and has, for the hello message. String keys only."
  def facts do
    {family, name} = :os.type()

    %{
      "os" => "#{family}/#{name}",
      "arch" => to_string(:erlang.system_info(:system_architecture)),
      "cores" => :erlang.system_info(:logical_processors_available) |> cores(),
      "hostname" => hostname(),
      "names" => names(),
      "user" => System.get_env("USER") || "",
      "home" => System.user_home() || "",
      "runner" => to_string(Application.spec(:loopyard_runner, :vsn) || "dev"),
      "claude" => version("claude", ["--version"]),
      "codex" => version("codex", ["--version"]),
      # Without the command line tools, `xcodebuild` is a stand-in that
      # asks to install them: it is not run then.
      "xcode" =>
        unless(LoopyardRunner.Needs.lacks?(LoopyardRunner.Needs.CommandLineTools),
          do: version("xcodebuild", ["-version"])
        ),
      "needs" => LoopyardRunner.Needs.report()
    }
    |> Map.merge(screen())
    |> Map.merge(hardware())
    |> Map.merge(LoopyardRunner.UnderKernel.facts())
  end

  @doc """
  This machine's own IPv4 address that a connection to `host` (an address
  or a name) leaves from: the one the system routes from, which is the
  local end of the runner's link to it. Nil when `host` does not resolve
  or nothing routes there. The server's page says it as where a machine
  linked from. (Tether does not give the listener's side the address a
  connection came from, so the runner says it.)
  """
  def address_towards(host) when is_binary(host) do
    with {:ok, ip} <- :inet.getaddr(String.to_charlist(host), :inet),
         {:ok, socket} <- :gen_udp.open(0, [:binary, active: false]) do
      # Connecting a datagram socket sends nothing: it only asks the
      # system which address it would leave from.
      try do
        with :ok <- :gen_udp.connect(socket, ip, 9),
             {:ok, {local, _port}} <- :inet.sockname(socket) do
          local |> :inet.ntoa() |> to_string()
        else
          _ -> nil
        end
      after
        :gen_udp.close(socket)
      end
    else
      _ -> nil
    end
  end

  @doc """
  What the machine is, as its maker names it, for its page: `model` (`Mac
  Studio`), `chip` (`Apple M1 Max`), `performance_cores` and
  `efficiency_cores` where the chip has both, `system` (`macOS 27.2`) and
  `booted_at` (unix seconds). Each only when the system says it.
  """
  def hardware do
    case :os.type() do
      {:unix, :darwin} -> darwin_hardware()
      {:unix, :linux} -> linux_hardware()
      _ -> %{}
    end
    |> Enum.reject(fn {_key, value} -> value in [nil, ""] end)
    |> Map.new()
  rescue
    _ -> %{}
  end

  defp darwin_hardware do
    %{
      "model" => profiled_model() || sysctl("hw.model"),
      "chip" => sysctl("machdep.cpu.brand_string"),
      "performance_cores" => int(sysctl("hw.perflevel0.logicalcpu")),
      "efficiency_cores" => int(sysctl("hw.perflevel1.logicalcpu")),
      "system" => darwin_system(),
      "booted_at" => boottime(sysctl("kern.boottime"))
    }
  end

  # The name on the box ("Mac Studio"), which only System Profiler knows.
  defp profiled_model do
    with {:ok, {out, 0}} <-
           within(5_000, "/usr/sbin/system_profiler", [
             "SPHardwareDataType",
             "-detailLevel",
             "mini"
           ]),
         [_, name] <- Regex.run(~r/Model Name:\s*(.+)/, out) do
      String.trim(name)
    else
      _ -> nil
    end
  end

  defp darwin_system do
    with {:ok, {out, 0}} <- within(3_000, "/usr/bin/sw_vers", ["-productVersion"]) do
      "macOS " <> String.trim(out)
    else
      _ -> nil
    end
  end

  defp sysctl(key) do
    case within(3_000, "/usr/sbin/sysctl", ["-n", key]) do
      {:ok, {out, 0}} -> String.trim(out)
      _ -> nil
    end
  end

  @doc "When this machine started, in unix seconds, or nil when it does not say."
  def booted_at do
    case :os.type() do
      {:unix, :darwin} -> boottime(sysctl("kern.boottime"))
      {:unix, :linux} -> linux_booted_at()
      _ -> nil
    end
  end

  @doc false
  def boottime(text) when is_binary(text) do
    case Regex.run(~r/sec = (\d+)/, text) do
      [_, sec] -> String.to_integer(sec)
      _ -> nil
    end
  end

  def boottime(_), do: nil

  defp linux_hardware do
    %{
      "model" => read_trim("/sys/devices/virtual/dmi/id/product_name"),
      "chip" => cpuinfo_model(read_trim("/proc/cpuinfo")),
      "system" => os_release(read_trim("/etc/os-release")),
      "booted_at" => linux_booted_at()
    }
  end

  defp linux_booted_at do
    with text when is_binary(text) <- read_trim("/proc/uptime"),
         {up, _} <- Float.parse(text) do
      System.system_time(:second) - trunc(up)
    else
      _ -> nil
    end
  end

  @doc false
  def cpuinfo_model(nil), do: nil

  def cpuinfo_model(text) do
    case Regex.run(~r/^model name\s*:\s*(.+)$/m, text) do
      [_, name] -> String.trim(name)
      _ -> nil
    end
  end

  @doc false
  def os_release(nil), do: nil

  def os_release(text) do
    case Regex.run(~r/^PRETTY_NAME="?([^"\n]+)"?$/m, text) do
      [_, name] -> name
      _ -> nil
    end
  end

  defp read_trim(path) do
    case File.read(path) do
      {:ok, text} -> String.trim(text)
      _ -> nil
    end
  end

  defp int(nil), do: nil

  defp int(text) do
    case Integer.parse(text) do
      {n, ""} -> n
      _ -> nil
    end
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
  var owner = $.responsibility_get_pid_responsible_for_pid(me);
  ($.CGPreflightScreenCaptureAccess() ? 'yes' : 'no') + ' ' +
    (owner === me ? 'self' : owner);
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

  # A detached launch can leave the probe itself responsible. That PID is
  # already gone by the time ps could inspect it.
  defp app_name("self"), do: "osascript"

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

  defp within(ms, exe, args), do: Probe.run(exe, args, ms)

  defp cores(n) when is_integer(n), do: n
  defp cores(_unknown), do: :erlang.system_info(:schedulers_online)

  defp hostname do
    case :inet.gethostname() do
      {:ok, name} -> to_string(name)
      _ -> ""
    end
  end

  # What else this machine is called on its networks, for a link to it by
  # name or address (`vnc://studio.local`) to be told from any other: its
  # Bonjour name, which on a Mac need not be its hostname, and its addresses.
  defp names do
    addresses =
      case :inet.getifaddrs() do
        {:ok, ifs} ->
          for {_name, opts} <- ifs,
              {:addr, {a, b, _, _} = ip} <- opts,
              a != 127 and {a, b} != {169, 254},
              do: ip |> :inet.ntoa() |> to_string()

        _ ->
          []
      end

    Enum.uniq(bonjour() ++ addresses)
  end

  defp bonjour do
    with {:unix, :darwin} <- :os.type(),
         {:ok, {out, 0}} <- within(2_000, "/usr/sbin/scutil", ["--get", "LocalHostName"]),
         name when name != "" <- String.trim(out) do
      [name <> ".local"]
    else
      _ -> []
    end
  end

  @doc """
  The line of a tool's `--version` output that holds its version (a
  banner or a warning may come first), else its first line.
  """
  def version_line(out) do
    lines = out |> String.split("\n", trim: true) |> Enum.map(&String.trim/1)
    Enum.find(lines, &(&1 =~ ~r/\d+\.\d+\.\d+/)) || List.first(lines)
  end

  # The line a tool prints for its version, or nil when it isn't there.
  @doc false
  def version(cmd, args) do
    exe =
      path()
      |> String.split(":", trim: true)
      |> Enum.map(&Path.join(&1, cmd))
      |> Enum.find(&File.regular?/1)

    if exe do
      case Probe.run(exe, args, 8_000, [{"PATH", path()}]) do
        {:ok, {out, 0}} -> version_line(out)
        _ -> nil
      end
    end
  rescue
    _ -> nil
  end

  @doc "Load averages, logical CPUs and the runner's own memory, for vitals. String keys only."
  def load do
    %{
      "load" => loadavg(),
      "cpus" => cores(:erlang.system_info(:logical_processors_available)),
      "runner_memory" => :erlang.memory(:total)
    }
  end

  @doc """
  Each logical CPU's use since this process last asked, a whole percent in
  CPU order, as `%{"per_cpu" => [...]}`; nothing where it cannot tell. A
  machine's sum hides one core held at 100% (a build on one thread) and nine
  idle, and a load average counts threads waiting on the disk: a core's own
  use is the figure that says it is busy (os_mon's `cpu_sup`, which reads
  the kernel's per-CPU ticks on macOS and Linux).
  """
  def per_cpu do
    if cpu_sup?(), do: per_cpu_now(), else: %{}
  end

  @compile {:no_warn_undefined, :cpu_sup}

  # os_mon is not one of the runner's applications, so that nothing of it but
  # its cpu_sup ever starts, here, once. The runner's layer asks the boot
  # layer to lend it (`Loopyard.Bundle`). Where it is not there, nothing is
  # said about cores.
  defp cpu_sup? do
    case :persistent_term.get({__MODULE__, :cpu_sup}, nil) do
      nil ->
        started? =
          with :ok <- loaded(:os_mon) do
            for {key, value} <- [start_memsup: false, start_disksup: false, start_os_sup: false],
                do: Application.put_env(:os_mon, key, value)

            match?({:ok, _}, Application.ensure_all_started(:os_mon))
          else
            _ -> false
          end

        :persistent_term.put({__MODULE__, :cpu_sup}, started?)
        started?

      started? ->
        started?
    end
  end

  defp loaded(app) do
    case Application.load(app) do
      :ok -> :ok
      {:error, {:already_loaded, ^app}} -> :ok
      error -> error
    end
  end

  defp per_cpu_now do
    case :cpu_sup.util([:per_cpu]) do
      [_ | _] = cpus ->
        busy =
          cpus
          |> Enum.sort_by(&elem(&1, 0))
          |> Enum.map(fn {_id, busy, _idle, _misc} -> busy |> round() |> max(0) |> min(100) end)

        %{"per_cpu" => busy}

      _ ->
        %{}
    end
  catch
    _, _ -> %{}
  end

  @doc """
  The disk agents work on (the home folder's): `disk_total_kb` and
  `disk_free_kb`, what a program may still write. One `df`, which reads the
  file system's own count and walks nothing; nothing when it will not say.

  On macOS `df` leaves out what the system clears by itself as room is
  needed (local Time Machine snapshots, caches): a Mac that Finder says has
  hundreds of gigabytes looked nearly full here. Free is macOS's own figure
  there, the one Finder shows, and `disk_now_kb` what `df` says is free
  this moment; `df` alone when macOS will not say.
  """
  def disk(path \\ System.user_home() || "/") do
    case System.cmd("df", ["-kP", path], stderr_to_stdout: true) do
      {text, 0} -> text |> df() |> with_purgeable(purgeable_free(path))
      _ -> %{}
    end
  rescue
    _ -> %{}
  end

  @doc false
  def with_purgeable(%{"disk_total_kb" => total, "disk_free_kb" => now} = disk, free)
      when is_integer(free) and free > 0 do
    %{disk | "disk_free_kb" => free |> max(now) |> min(total)} |> Map.put("disk_now_kb", now)
  end

  def with_purgeable(disk, _unknown), do: disk

  @free_script """
  ObjC.import("Foundation")
  function run(a) {
    const free = Ref()
    $.NSURL.fileURLWithPath(a[0]).getResourceValueForKeyError(
      free, $.NSURLVolumeAvailableCapacityForImportantUsageKey, null)
    return String(ObjC.unwrap(free[0]))
  }
  """

  # In KB, or nil: not a Mac, or it did not say in time.
  defp purgeable_free(path) do
    with {:unix, :darwin} <- :os.type(),
         {:ok, {text, 0}} <-
           within(2_000, "/usr/bin/osascript", ["-l", "JavaScript", "-e", @free_script, path]),
         {bytes, ""} <- Integer.parse(String.trim(text)) do
      div(bytes, 1024)
    else
      _ -> nil
    end
  end

  @doc false
  def df(text) do
    with [_header, line | _] <- String.split(text, "\n", trim: true),
         [_fs, total, _used, free | _] <- String.split(line),
         {total, ""} <- Integer.parse(total),
         {free, ""} <- Integer.parse(free) do
      %{"disk_total_kb" => total, "disk_free_kb" => free}
    else
      _ -> %{}
    end
  end

  @doc """
  The machine's memory: `mem_total_kb`, `mem_used_kb` and
  `mem_available_kb` (what could be given to a new program without
  swapping: on Linux the kernel's own estimate, on macOS what is not used),
  or nothing when the system will not say. Used is what programs hold and cannot give back at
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

  @doc "Memory from the text of `/proc/meminfo`."
  def meminfo(text) do
    kb =
      for line <- String.split(text, "\n", trim: true),
          [key, value | _] <- [String.split(line, [":", " "], trim: true)],
          {n, ""} <- [Integer.parse(value)],
          into: %{},
          do: {key, n}

    case kb do
      %{"MemTotal" => total, "MemAvailable" => free} ->
        %{"mem_total_kb" => total, "mem_used_kb" => total - free, "mem_available_kb" => free}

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

      total_kb = div(total, 1024)
      used_kb = div(used * String.to_integer(size), 1024)

      %{
        "mem_total_kb" => total_kb,
        "mem_used_kb" => used_kb,
        "mem_available_kb" => max(total_kb - used_kb, 0)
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
