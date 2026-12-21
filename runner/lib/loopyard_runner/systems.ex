defmodule LoopyardRunner.Systems do
  @moduledoc """
  One small profile per operating system, saying which way it has of
  doing each ability (`LoopyardRunner.Abilities`). The one place the
  runner's abilities ask which system this is; everything above it asks
  the profile.

    * macOS: a shell on a pty (`LoopyardRunner.Shell.Pty`).
    * Linux: the same code (forkpty and the login shell are the same
      there, and the helper builds with `-lutil`). Not run on Linux yet.
    * Windows: nothing yet. A shell there would be ConPTY, and a screen
      RDP, behind the same abilities: the stream carries bytes and a size,
      nothing of a pty's own.

  `:loopyard_runner, :system` names another profile, for tests.
  """

  @callback abilities() :: %{optional(String.t()) => module()}

  @doc "This system's profile."
  def current,
    do: Application.get_env(:loopyard_runner, :system) || for_os(:os.type())

  @doc false
  def for_os({:unix, :darwin}), do: __MODULE__.MacOS
  def for_os({:unix, :linux}), do: __MODULE__.Linux
  def for_os(_other), do: __MODULE__.None

  defmodule MacOS do
    @moduledoc "macOS: a login shell on a pty."
    @behaviour LoopyardRunner.Systems
    @impl true
    def abilities, do: %{"shell" => LoopyardRunner.Shell.Pty}
  end

  defmodule Linux do
    @moduledoc "Linux: the same pty shell as macOS (assumed, not yet run there)."
    @behaviour LoopyardRunner.Systems
    @impl true
    def abilities, do: %{"shell" => LoopyardRunner.Shell.Pty}
  end

  defmodule None do
    @moduledoc "Windows, and any other system: nothing yet."
    @behaviour LoopyardRunner.Systems
    @impl true
    def abilities, do: %{}
  end
end
