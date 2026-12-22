defmodule LoopyardRunner.Opener do
  @moduledoc """
  How a system opens a screen sharing address (`vnc://127.0.0.1:PORT`) in
  its own viewer, for `LoopyardRunner.ScreenViewer`: one small module per
  operating system, named in its profile (`LoopyardRunner.Systems`) as
  `"screen-viewer" => {:viewer, module}`.

    * macOS: `open`, which hands a `vnc://` address to Apple's Screen
      Sharing. Available where that app is.
    * Linux: `xdg-open`, which hands it to whatever the desktop has for
      `vnc://`, when there is a desktop to show it on. Not run on Linux yet.
    * Windows: none (its screen would be RDP, another protocol).

  Tests name a stand-in (`:loopyard_runner, :system`), so a test never
  starts a real viewer.
  """

  @doc "Whether this system can open a viewer now."
  @callback available?() :: boolean()

  @doc "Open `url` in the system's viewer: `:ok` once it was handed over."
  @callback open(url :: String.t()) :: :ok | {:error, term()}

  @doc false
  # Run `exe` with `args`, given at most `ms`: `:ok` when it said 0.
  def run(exe, args, ms \\ 10_000) do
    task = Task.async(fn -> System.cmd(exe, args, stderr_to_stdout: true) end)

    case Task.yield(task, ms) || Task.shutdown(task, :brutal_kill) do
      {:ok, {_out, 0}} -> :ok
      _ -> {:error, :not_opened}
    end
  end

  defmodule MacOS do
    @moduledoc "macOS: Apple's Screen Sharing, by `open vnc://…`."
    @behaviour LoopyardRunner.Opener

    @app "/System/Applications/Utilities/Screen Sharing.app"

    @impl true
    def available?, do: File.exists?("/usr/bin/open") and File.dir?(@app)

    @impl true
    def open("vnc://" <> _ = url), do: LoopyardRunner.Opener.run("/usr/bin/open", [url])
  end

  defmodule Linux do
    @moduledoc "Linux: the desktop's own handler for `vnc://`, by `xdg-open` (not run yet)."
    @behaviour LoopyardRunner.Opener

    @impl true
    def available?,
      do:
        System.find_executable("xdg-open") != nil and
          (System.get_env("DISPLAY") || System.get_env("WAYLAND_DISPLAY")) != nil

    @impl true
    def open("vnc://" <> _ = url) do
      case System.find_executable("xdg-open") do
        nil -> {:error, :not_opened}
        exe -> LoopyardRunner.Opener.run(exe, [url])
      end
    end
  end
end
