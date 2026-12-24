defmodule Loopyard.Bundle do
  @moduledoc """
  The stack of layers a machine's boot layer runs (`LoopyardKernel`, on
  `Keel`): cut from the same build as the server, so the two always match,
  and offered by the server over the kernel link (`Loopyard.KernelLink`).

      1-link.layer     `LoopyardLink`: Tether, Keel's link and Loopyard's
                       choices for it. How a machine reaches this server
      2-runner.layer   `:loopyard_runner` and what else it needs, entered at
                       `LoopyardRunner.UnderKernel`; its manifest also says
                       the `Loopyard.Wire` version it speaks

  Each is named by the hash of its bytes and swapped only when that
  changes: a change to the runner alone leaves the link up through it.

  `mix package` cuts them from the release it just assembled into the
  kernel's `priv/layers/`: the server offers them, and the packed program
  runs them as its first stack (`LoopyardKernel.seed/0`). `mix
  loopyard.bundle` cuts them from this checkout's build, for tests and a
  server started from a checkout (`config :loopyard, bundle: folder`).
  """

  @runner "Elixir.LoopyardRunner.UnderKernel"

  @doc """
  Cut the stack into the folder `dir`, `lib` giving an application's folder
  in the build it is cut from. Options: `name`, `erts`, `link_name`, and
  for tests `apps` (one layer of these alone) and `start`. Returns what
  `Keel.Bundle.read/1` does, with `build`, the boot layer's it is for.
  """
  def cut(lib, dir, opts \\ []) do
    name = Keyword.get(opts, :name, to_string(Application.spec(:loopyard, :vsn) || "dev"))

    boot =
      [
        kernel: :loopyard_kernel,
        exact: LoopyardKernel.exact(),
        runtime: LoopyardKernel.lent()
      ] ++ Keyword.take(opts, [:erts])

    layers =
      if apps = opts[:apps] do
        alone = [name: name, apps: apps, start: Keyword.get(opts, :start, [])]
        [Keel.Bundle.cut(lib, Path.join(dir, "1-test.layer"), boot ++ alone)]
      else
        # Named the same in every release, so the same link is the same
        # layer whatever the release is called.
        link =
          Keel.Bundle.cut(
            lib,
            Path.join(dir, "1-link.layer"),
            boot ++
              [
                root: :loopyard_link,
                enter: "Elixir.LoopyardLink",
                name: Keyword.get(opts, :link_name, "link")
              ]
          )

        runner =
          Keel.Bundle.cut(
            lib,
            Path.join(dir, "2-runner.layer"),
            boot ++
              [
                below: [link],
                root: :loopyard_runner,
                asks: [:os_mon],
                enter: @runner,
                name: name,
                state: LoopyardRunner.UnderKernel.state(),
                extra: %{"wire" => Loopyard.Wire.version()}
              ]
          )

        [link, runner]
      end

    layers
    |> Enum.map(& &1.file)
    |> Keel.Bundle.read()
    |> Map.put(:build, hd(layers).build)
  end

  @doc """
  The stack this server offers (`Keel.Bundle.read/1`), or nil when it has
  none. The packed server's is the kernel's `priv/layers/`; one run from a
  checkout has the one in the folder `config :loopyard, bundle:` or
  `LOOPYARD_BUNDLE` names, or none.
  """
  def current, do: Keel.Bundle.read(files())

  defp files do
    case Application.get_env(:loopyard, :bundle) || System.get_env("LOOPYARD_BUNDLE") do
      nil -> LoopyardKernel.seed()
      dir -> dir |> Path.join("*.layer") |> Path.wildcard() |> Enum.sort()
    end
  end

  @doc "What the kernel contract offers for the stack `bundle`."
  defdelegate offer(bundle), to: Keel.Bundle

  @doc "Part `n` of the layer `hash` of `bundle`, or nil."
  def part(bundle, hash, n) do
    case Keel.Bundle.part(bundle, hash, n) do
      {:ok, bin} -> bin
      _ -> nil
    end
  end
end
