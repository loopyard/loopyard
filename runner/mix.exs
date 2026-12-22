defmodule Mix.Tasks.Compile.LoopyardPty do
  @moduledoc """
  Builds `priv/loopyard-pty` from `c_src/loopyard_pty.c`: the small
  program that gives the runner a terminal (`LoopyardRunner.Pty`), which
  Erlang cannot make. It is built where Loopyard is built (a C compiler is
  needed there, as Xcode's command line tools give one) and travels in the
  runner's `priv`, so a machine that runs it needs no compiler. Without a
  compiler the runner is built all the same and its machine says it has no
  shell (`LoopyardRunner.Abilities`).
  """
  use Mix.Task.Compiler

  @dir __DIR__

  @impl true
  def run(_args) do
    source = Path.join(@dir, "c_src/loopyard_pty.c")
    target = Path.join(@dir, "priv/loopyard-pty")

    cond do
      match?({:win32, _}, :os.type()) ->
        {:noop, []}

      not Mix.Utils.stale?([source], [target]) ->
        {:noop, []}

      cc = System.get_env("CC") || System.find_executable("cc") ->
        File.mkdir_p!(Path.dirname(target))
        libs = if match?({:unix, :linux}, :os.type()), do: ["-lutil"], else: []
        args = ["-O2", "-Wall", "-o", target <> ".new", source] ++ libs

        case System.cmd(cc, args, stderr_to_stdout: true) do
          {_, 0} ->
            File.rename!(target <> ".new", target)
            File.chmod!(target, 0o755)
            {:ok, []}

          {out, _} ->
            Mix.shell().error("Could not build loopyard-pty: " <> out)
            {:error, []}
        end

      true ->
        Mix.shell().info("No C compiler: the runner is built without a terminal.")
        {:noop, []}
    end
  end
end

defmodule LoopyardRunner.MixProject do
  use Mix.Project

  def project do
    [
      app: :loopyard_runner,
      version: "0.1.0",
      elixir: "~> 1.18",
      start_permanent: Mix.env() == :prod,
      compilers: Mix.compilers() ++ [:loopyard_pty],
      deps: deps()
    ]
  end

  def application do
    [extra_applications: [:logger, :crypto, :ssl], mod: {LoopyardRunner.Application, []}]
  end

  defp deps do
    [
      {:mint_web_socket, "~> 1.0"},
      {:castore, "~> 1.0"},
      # What a machine keeps and never takes from the server: its key, the
      # server's pin (`Loopyard.Pin`), and the kernel that runs this runner
      # as a bundle (`LoopyardRunner.UnderKernel`).
      {:loopyard_kernel, path: "../kernel"},
      # Generic: bundles, their transfer and the contract (`keel/`).
      {:keel, path: "../keel"},
      # The link to a mothership on the same machine (`Loopyard.Wire.Shapes`).
      {:tether,
       git: "https://github.com/loopyard/tether.git",
       ref: "1529987295d349d705b9face6f74a5283f26f2e6"}
    ]
  end
end
