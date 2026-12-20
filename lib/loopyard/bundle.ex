defmodule Loopyard.Bundle do
  @moduledoc """
  The runner as a bundle a machine's kernel runs (`LoopyardKernel`, on
  `Keel`): cut from the same build as the server, so the two always
  match, and offered by the server over the kernel link
  (`Loopyard.KernelLink`).

  Loopyard's choices for `Keel.Bundle.cut/3`: the kernel is
  `:loopyard_kernel` (it and everything it needs are left out), the
  bundle is `:loopyard_runner` and what it needs, started, entered at
  `LoopyardRunner.UnderKernel`; the manifest also says the
  `Loopyard.Wire` version it speaks.

  `mix package` cuts one from the release it just assembled into the
  kernel's `priv/runner.bundle`: the server offers it, and the packed
  program runs it as its first bundle (`LoopyardKernel.seed/0`). `mix
  loopyard.bundle` cuts one from this checkout's build, for tests and a
  server started from a checkout (`config :loopyard, bundle: path`).
  """

  @entry "Elixir.LoopyardRunner.UnderKernel"

  @doc """
  Cut the bundle into `file`, `lib` giving an application's folder in the
  build it is cut from. Options: `name`, `apps` (instead of the runner's,
  for tests), `start`, `erts`. Returns `Keel.Bundle.cut/3`'s map.
  """
  def cut(lib, file, opts \\ []) do
    Keel.Bundle.cut(
      lib,
      file,
      [
        kernel: :loopyard_kernel,
        exact: LoopyardKernel.exact(),
        root: :loopyard_runner,
        start: Keyword.get(opts, :start, [:loopyard_runner]),
        enter: @entry,
        name: Keyword.get(opts, :name, to_string(Application.spec(:loopyard, :vsn) || "dev")),
        extra: %{"wire" => Loopyard.Wire.version()}
      ] ++ Keyword.take(opts, [:apps, :erts])
    )
  end

  @doc """
  The bundle this server offers (`Keel.Bundle.read/1`), or nil when it has
  none. The packed server's is the kernel's `priv/runner.bundle`; one run
  from a checkout has the one `config :loopyard, bundle:` or
  `LOOPYARD_BUNDLE` names, or none.
  """
  def current, do: Keel.Bundle.read(path())

  defp path do
    Application.get_env(:loopyard, :bundle) || System.get_env("LOOPYARD_BUNDLE") ||
      LoopyardKernel.seed()
  end

  @doc "What the kernel contract offers for `bundle`."
  defdelegate offer(bundle), to: Keel.Bundle

  @doc "Part `n` of `bundle`'s bytes, or nil."
  def part(bundle, n) do
    case Keel.Transfer.part(bundle.path, bundle.size, n) do
      {:ok, bin} -> bin
      _ -> nil
    end
  end
end
