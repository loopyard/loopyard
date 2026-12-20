defmodule LoopyardKernel do
  @moduledoc """
  The kernel: what a machine keeps of Loopyard and never takes from the
  server. It holds the machine's key and the server's pin
  (`LoopyardKernel.MachineKey`, `Loopyard.Pin`), keeps the bundles it was
  given on disk (`LoopyardKernel.Store`), runs one of them in this VM
  (`LoopyardKernel.Loader`), and keeps one link to the server over Tether
  that tells it which (`LoopyardKernel.Link`, speaking
  `LoopyardKernel.Contract`).

  A bundle is the runner, cut from the same build as the server
  (`Loopyard.Bundle`). The kernel is small and its conversation almost
  never changes, so the server can change everything else on every
  machine without anyone visiting it.

  ## Its folder

  The runner's own (`~/.loopyard-runner`), so a machine that joined before
  the kernel keeps its key, its server's pin and its relay:

      machine.pem   this machine's key (`LoopyardKernel.MachineKey`)
      server-key    the server's pin, as the runner keeps it
      relay         the server's address at the relay, kept current by it
      kernel.json   {"link": "host:port", "server": name, "machine": name}
      kernel/       the kernel's own: bundles, downloads, state.json
  """

  @doc "The folder the kernel works out of."
  def home do
    Application.get_env(:loopyard_kernel, :home) ||
      Path.join(System.user_home() || System.tmp_dir!(), ".loopyard-runner")
  end

  @doc "A path under the kernel's own folder (`home/kernel/...`)."
  def path(parts), do: Path.join([home(), "kernel" | List.wrap(parts)])

  @doc """
  What `kernel.json` says, with the pin and the relay kept beside it:
  `%{link:, relay:, pin:, server:, machine:}`. Addresses are `{host, port}`.
  """
  def settings do
    kept =
      with {:ok, text} <- File.read(Path.join(home(), "kernel.json")),
           {:ok, map} when is_map(map) <- JSON.decode(text),
           do: map,
           else: (_ -> %{})

    %{
      link: address(kept["link"]),
      relay: address(read("relay")),
      pin:
        with(
          {:ok, pin} <- Loopyard.Pin.parse(read("server-key") || ""),
          do: pin,
          else: (_ -> nil)
        ),
      server: kept["server"] || "the server",
      machine: kept["machine"] || hostname()
    }
  end

  defp read(name) do
    case File.read(Path.join(home(), name)) do
      {:ok, text} -> String.trim(text)
      _ -> nil
    end
  end

  @doc "`\"host:port\"` (or `\"[v6]:port\"`) as `{host, port}`, or nil."
  def address(text) when is_binary(text) do
    with [_, host, port] <- Regex.run(~r/^\[?([^\[\]]+?)\]?:(\d{1,5})$/, String.trim(text)),
         {port, ""} when port in 1..65_535 <- Integer.parse(port),
         do: {host, port},
         else: (_ -> nil)
  end

  def address(_), do: nil

  @doc """
  The kernel link of a server whose machine link is at `{host, port}`: one
  port above it, as the machine link is two above the web port, so a
  server stays one number to remember (`Loopyard.KernelLink`).
  """
  def beside({host, port}), do: {host, port + 1}

  @doc """
  What this kernel is, for its hello and for a bundle's `needs`: its
  `build` (a digest of the code it carries that a bundle is compiled
  against), the runtime, and the machine. Every value a short string.
  """
  def about do
    {family, name} = :os.type()

    %{
      "build" => build(),
      "otp" => List.to_string(:erlang.system_info(:otp_release)),
      "erts" => List.to_string(:erlang.system_info(:version)),
      "elixir" => System.version(),
      "arch" => List.to_string(:erlang.system_info(:system_architecture)) |> String.slice(0, 64),
      "os" => "#{family}/#{name}"
    }
  end

  @doc """
  The applications a bundle is compiled against, whose code must be
  exactly the kernel's. The kernel carries its own application and every
  one it needs, and a bundle carries none of them (`Loopyard.Bundle`); of
  those, these are the Elixir ones, whose protocol
  implementations a bundle's consolidated protocols list and whose
  functions the runner calls. Not telemetry: an Erlang library's logger
  calls hold the path it was compiled at, so the same source built in two
  folders has two MD5s (found 2026-12-20); it has no protocols, and the
  runner does not call it.
  """
  def built_against, do: [:loopyard_kernel, :tether]

  @doc """
  The kernel's build: the first 16 hex digits of a SHA-256 over the MD5 of
  every module of `built_against/0`, in order. Exact, and the same for the
  same source on the same compiler wherever it was built (Tether's were
  identical across two builds), so it needs no bookkeeping of versions.
  `Loopyard.Bundle` computes it from the beams.
  """
  def build do
    built_against()
    |> Enum.flat_map(fn app ->
      {:ok, mods} = :application.get_key(app, :modules)
      Enum.map(mods, &{&1, &1.module_info(:md5)})
    end)
    |> fingerprint()
  end

  @doc false
  def fingerprint(pairs) do
    pairs
    |> Enum.sort()
    |> Enum.map(&elem(&1, 1))
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
    |> binary_part(0, 16)
  end

  @doc """
  Why this kernel cannot run a bundle that `needs` this, or nil when it
  can: the contract, OTP, Elixir and the kernel's build must be the ones
  it was cut against (its consolidated protocols are exact only then).
  """
  def cannot_run(needs) when is_map(needs) do
    here = Map.put(about(), "contract", hd(LoopyardKernel.Contract.versions()))

    Enum.find_value(~w(contract otp elixir build), fn key ->
      if needs[key] != here[key], do: unlike(key, needs[key], here[key])
    end)
  end

  defp unlike("build", need, have),
    do: "it was cut for another kernel (#{need}), and this one is #{have}"

  defp unlike("contract", need, have),
    do: "it speaks kernel contract #{need}, and this kernel speaks #{have}"

  defp unlike(key, need, have),
    do:
      "it was built for #{if key == "otp", do: "OTP", else: "Elixir"} #{need}, and this machine has #{have}"

  @doc "The bundle running now, or nil: what a bundle says it is."
  def running, do: :persistent_term.get({__MODULE__, :running}, nil)

  @doc false
  def put_running(hash), do: :persistent_term.put({__MODULE__, :running}, hash)

  defp hostname do
    {:ok, host} = :inet.gethostname()
    to_string(host)
  end
end
