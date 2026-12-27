defmodule LoopyardRunner.Systems do
  @moduledoc """
  One small profile per operating system, saying which way it has of
  doing each ability (`LoopyardRunner.Abilities`). The one place the
  runner's abilities ask which system this is; everything above it asks
  the profile.

    * macOS: a shell on a pty (`LoopyardRunner.Shell.Pty`), and its screen
      as a named machine port: Screen Sharing's RFB on its loopback at
      5900 (`LoopyardRunner.MachinePort`), and another machine's screen
      shown in Screen Sharing (`LoopyardRunner.Opener.MacOS`). Its High Performance mode also
      needs UDP 5900 to 5902, which a stream does not carry: standard
      mode only. Kept awake by `caffeinate` (`LoopyardRunner.Awake`).
    * Linux: the same shell code (forkpty and the login shell are the same
      there, and the helper builds with `-lutil`). Not run on Linux yet.
      No screen yet: a desktop there has no one VNC server to count on; a
      way would be one line naming the port its VNC server listens on.
      Another machine's screen opens in the desktop's own `vnc://`
      handler (`xdg-open`), where there is a desktop. Kept awake by
      `systemd-inhibit` where systemd is (shaped, not run there yet).
      Packs folders with the same driver as macOS (not run there yet).
    * Windows: nothing yet. A shell there would be ConPTY. Its screen
      would be RDP, another protocol, so another service and viewer, not
      `"screen"` or `"screen-viewer"` (which are RFB). Packing a folder
      is shaped and says it is unsupported
      (`LoopyardRunner.Pack.Driver.Windows` says what differs).

  macOS and Linux keep an agent's process and a shell running past the
  runner by `loopyard-keeper` (`keeper/0`, `LoopyardRunner.Keeper`), the
  same C program on both; Windows has no way yet, so there they end with
  the runner, as before.

  A profile also says which builds of a coding agent fit the machine
  (`platform/0`, for `LoopyardRunner.Tools`) and what those agents need
  from the system that Loopyard does not bring itself (`needs/0`, for
  `LoopyardRunner.Needs`).

  `:loopyard_runner, :system` names another profile, for tests.
  """

  @doc """
  The ways this system has, by service name: a module, `{:port, n}`
  for a named port of the machine itself (`LoopyardRunner.MachinePort`),
  `{:viewer, opener}` for showing another machine's screen here
  (`LoopyardRunner.ScreenViewer`, `LoopyardRunner.Opener`),
  `{:hold, way}` for what the runner holds while it runs
  (`LoopyardRunner.Awake`), or `{:pack, driver}` for packing a folder
  into a stream and unpacking one (`LoopyardRunner.Pack`).
  """
  @callback abilities() :: %{
              optional(String.t()) =>
                module()
                | {:port, 1..65_535}
                | {:viewer, module()}
                | {:hold, module()}
                | {:pack, module()}
            }

  @doc """
  The system and processor as release servers name them (`{"darwin",
  "arm64"}`), or nil where Loopyard installs no agents.
  """
  @callback platform() :: {String.t(), String.t()} | nil

  @doc "What agents need from this system (`LoopyardRunner.Needs` modules)."
  @callback needs() :: [module()]

  @doc """
  How this system keeps a long-lived child (an agent's process, a shell)
  running past its runner (`LoopyardRunner.Keeper`), or nil: then a child
  is a port of the runner's VM and ends with it, and a switch waits for
  idle or Update now.
  """
  @callback keeper() :: module() | nil

  @doc "The way this machine keeps children past its runner, when it has one and carries it."
  def keeper do
    case current().keeper() do
      nil -> nil
      way -> if way.carried?(), do: way
    end
  end

  @doc "This system's profile."
  def current,
    do: Application.get_env(:loopyard_runner, :system) || for_os(:os.type())

  @doc false
  def for_os({:unix, :darwin}), do: __MODULE__.MacOS
  def for_os({:unix, :linux}), do: __MODULE__.Linux
  def for_os(_other), do: __MODULE__.None

  @doc false
  # The processor the BEAM was built for, as release servers name it.
  def beam_arch do
    case :erlang.system_info(:system_architecture) |> to_string() do
      "aarch64" <> _ -> "arm64"
      "arm64" <> _ -> "arm64"
      "x86_64" <> _ -> "x64"
      _ -> nil
    end
  end

  defmodule MacOS do
    @moduledoc """
    macOS: a login shell on a pty, and the screen through Screen Sharing
    (when someone at the Mac turned it on). Agents for the Mac's own processor
    (a runner under Rosetta still fetches Apple silicon builds on Apple
    silicon), and they need the command line tools (git, and the
    compilers a project builds with).
    """
    @behaviour LoopyardRunner.Systems
    @impl true
    def abilities,
      do: %{
        "shell" => LoopyardRunner.Shell.Pty,
        "screen" => {:port, 5900},
        "screen-viewer" => {:viewer, LoopyardRunner.Opener.MacOS},
        "awake" => {:hold, LoopyardRunner.Awake.Caffeinate},
        "pack" => {:pack, LoopyardRunner.Pack.Driver.Posix}
      }

    @impl true
    def platform do
      arch = if apple_silicon?(), do: "arm64", else: LoopyardRunner.Systems.beam_arch()
      arch && {"darwin", arch}
    end

    # True on Apple silicon whatever the runner itself was built for.
    defp apple_silicon? do
      case LoopyardRunner.OS.Probe.run("/usr/sbin/sysctl", ["-n", "hw.optional.arm64"], 3_000) do
        {:ok, {"1" <> _, 0}} -> true
        _ -> false
      end
    end

    @impl true
    def needs, do: [LoopyardRunner.Needs.CommandLineTools, LoopyardRunner.Needs.Git]

    @impl true
    def keeper, do: LoopyardRunner.Keeper
  end

  defmodule Linux do
    @moduledoc "Linux: the same pty shell as macOS (assumed, not yet run there)."
    @behaviour LoopyardRunner.Systems
    @impl true
    def abilities,
      do: %{
        "shell" => LoopyardRunner.Shell.Pty,
        "screen-viewer" => {:viewer, LoopyardRunner.Opener.Linux},
        "awake" => {:hold, LoopyardRunner.Awake.SystemdInhibit},
        "pack" => {:pack, LoopyardRunner.Pack.Driver.Posix}
      }

    @impl true
    def platform do
      arch = LoopyardRunner.Systems.beam_arch()
      arch && {"linux", arch}
    end

    @impl true
    def needs, do: [LoopyardRunner.Needs.Git]

    @impl true
    def keeper, do: LoopyardRunner.Keeper
  end

  defmodule None do
    @moduledoc "Windows, and any other system: nothing yet."
    @behaviour LoopyardRunner.Systems
    @impl true
    def abilities, do: %{"pack" => {:pack, LoopyardRunner.Pack.Driver.Windows}}
    @impl true
    def platform, do: nil
    @impl true
    def needs, do: []
    @impl true
    def keeper, do: nil
  end
end
