defmodule Loopyard.Login do
  @moduledoc """
  Loopyard as something this Mac keeps running: started at login, started
  again if it ends, with no terminal window to keep open.

  That is one launchd agent, a small file in `~/Library/LaunchAgents` that
  runs `loopyard server start` with the flags it was installed with. launchd
  does the keeping; nothing here watches anything.
  """

  # Loopyard 1 runs on this name without the 2; the two must not take each other's place.
  @label "ai.loopyard2.server"

  def label, do: @label
  def file, do: Path.expand("~/Library/LaunchAgents/#{@label}.plist")
  def installed?, do: File.exists?(file())
  def log, do: Loopyard.path("server.log")

  @doc """
  The launchd agent, as text. `flags` are the words after `server start`. The
  PATH is the one of the terminal it was installed from, so agents find what
  that terminal finds; launchd's own is nearly empty.
  """
  def plist(exe, flags, path, log, label \\ @label, words \\ ["server", "start"]) do
    args =
      Enum.map_join([exe | words ++ flags], "\n", &"    <string>#{xml(&1)}</string>")

    """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
      <key>Label</key>
      <string>#{label}</string>
      <key>ProgramArguments</key>
      <array>
    #{args}
      </array>
      <key>EnvironmentVariables</key>
      <dict>
        <key>PATH</key>
        <string>#{xml(path)}</string>
      </dict>
      <key>RunAtLoad</key>
      <true/>
      <key>KeepAlive</key>
      <true/>
      <key>ProcessType</key>
      <string>Interactive</string>
      <key>StandardOutPath</key>
      <string>#{xml(log)}</string>
      <key>StandardErrorPath</key>
      <string>#{xml(log)}</string>
    </dict>
    </plist>
    """
  end

  defp xml(text) do
    text
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
  end

  @doc "Write the agent and hand it to launchd, which starts Loopyard at once."
  def install(exe, flags) do
    with :ok <- mac() do
      File.mkdir_p!(Path.dirname(file()))
      File.write!(file(), plist(exe, flags, System.get_env("PATH", ""), log()))
      launchctl(["bootout", target() <> "/" <> @label])

      case launchctl(["bootstrap", target(), file()]) do
        {_, 0} -> :ok
        {out, _} -> {:error, "launchd would not take it: " <> String.trim(out)}
      end
    end
  end

  # A runner for a server on another machine is kept going the same way,
  # under a name of its own so both can live on one Mac.
  @runner_label "ai.loopyard2.runner"

  def runner_label, do: @runner_label
  def runner_file, do: Path.join(Path.dirname(file()), @runner_label <> ".plist")

  @doc """
  Keep `loopyard runner start` with `flags` running on this Mac: started
  now, at every login, and again if it ends. Its output goes to `log`.
  """
  def install_runner(exe, flags, log) do
    with :ok <- mac() do
      File.mkdir_p!(Path.dirname(runner_file()))

      File.write!(
        runner_file(),
        plist(exe, flags, System.get_env("PATH", ""), log, @runner_label, ["runner", "start"])
      )

      launchctl(["bootout", target() <> "/" <> @runner_label])

      case launchctl(["bootstrap", target(), runner_file()]) do
        {_, 0} -> :ok
        {out, _} -> {:error, "launchd would not take it: " <> String.trim(out)}
      end
    end
  end

  @doc "Whether a runner is set to start at login on this Mac."
  def runner_installed?, do: File.exists?(runner_file())

  @doc """
  Stop keeping a runner going on this Mac. Its file goes first: a runner
  that takes itself off (removed, turned away) is stopped by the bootout,
  and must not leave a file that starts it again at the next login.
  """
  def uninstall_runner do
    with :ok <- mac() do
      was = File.exists?(runner_file())
      File.rm(runner_file())
      launchctl(["bootout", target() <> "/" <> @runner_label])
      if was, do: :ok, else: :not_installed
    end
  end

  @doc "Take the agent away from launchd, which stops Loopyard, and remove its file."
  def uninstall do
    with :ok <- mac() do
      was = installed?()
      launchctl(["bootout", target() <> "/" <> @label])
      File.rm(file())
      if was, do: :ok, else: :not_installed
    end
  end

  defp mac do
    if :os.type() == {:unix, :darwin},
      do: :ok,
      else: {:error, "Starting at login is only made for macOS so far."}
  end

  defp target do
    {uid, 0} = System.cmd("id", ["-u"])
    "gui/" <> String.trim(uid)
  end

  defp launchctl(args), do: System.cmd("launchctl", args, stderr_to_stdout: true)
end
