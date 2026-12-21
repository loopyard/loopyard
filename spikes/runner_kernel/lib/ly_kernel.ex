defmodule LyKernel do
  @moduledoc """
  The part of a machine's Loopyard that is installed and never replaced by
  code from the server: it holds the machine's key and the server's pin,
  keeps one Tether connection to the server under the kernel contract
  (`LyKernel.Link`), and runs the bundle the server says (`LyKernel.Loader`).

  Its API to a loaded bundle is this module and `LyKernel.Key`: what a
  bundle may call, frozen with `contract/0`.
  """

  # The kernel contract: the Tether protocol "loopyard.kernel" speaks this
  # version, and a bundle says the version it needs (`"needs"`).
  @contract 1

  def contract, do: @contract
  def protocol, do: "loopyard.kernel"

  @doc "Where the kernel keeps its files."
  def home, do: env("LYK_HOME", Path.join(System.user_home!(), ".loopyard-kernel"))

  @doc "The server as `{host, port}` for the kernel contract."
  def server do
    [host, port] = env("LYK_SERVER", "127.0.0.1:5711") |> String.split(":")
    {String.to_charlist(host), String.to_integer(port)}
  end

  @doc "The server's pin, `sha256//...`."
  def pin, do: env("LYK_PIN", nil) || File.read!(Path.join(home(), "pin")) |> String.trim()

  @doc "What this machine is called."
  def machine, do: env("LYK_MACHINE", "machine")

  @doc "The bundle running now, or nil (for a bundle to say in its own hello)."
  def running, do: :persistent_term.get({__MODULE__, :running}, nil)

  @doc false
  def put_running(hash), do: :persistent_term.put({__MODULE__, :running}, hash)

  @doc """
  What a bundle must match to run here. `"tether"` is a digest of the
  loaded Tether modules' MD5s: exact, and needs no bookkeeping of refs.
  """
  def runtime do
    %{
      "kernel" => @contract,
      "otp" => List.to_string(:erlang.system_info(:otp_release)),
      "erts" => List.to_string(:erlang.system_info(:version)),
      "elixir" => System.version(),
      "tether" => tether(),
      "arch" => List.to_string(:erlang.system_info(:system_architecture))
    }
  end

  @doc "The fingerprint of the Tether this VM runs."
  def tether do
    {:ok, mods} = :application.get_key(:tether, :modules)

    mods
    |> Enum.sort()
    |> Enum.map(fn m -> m.module_info(:md5) end)
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
    |> binary_part(0, 16)
  end

  @doc "Why this kernel cannot run a bundle needing `needs`, or nil when it can."
  def cannot_run(needs) do
    here = runtime()

    Enum.find_value(["kernel", "otp", "elixir", "tether"], fn key ->
      if needs[key] != here[key],
        do: "needs #{key} #{inspect(needs[key])}, this kernel has #{inspect(here[key])}"
    end)
  end

  defp env(name, default), do: System.get_env(name) || default
end
