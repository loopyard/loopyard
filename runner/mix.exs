defmodule Mix.Tasks.Compile.LoopyardPty do
  @moduledoc """
  Builds the runner's two small C helpers into `priv`: `loopyard-pty`
  from `c_src/loopyard_pty.c`, the terminal for `loopyard shell`
  (`LoopyardRunner.Pty`), which Erlang cannot make, and `loopyard-keeper`
  from `c_src/loopyard_keeper.c`, which holds an agent's process or a
  shell so it outlives the runner (`LoopyardRunner.Keeper`). It is built where Loopyard is built (a C compiler is
  needed there, as Xcode's command line tools give one) and travels in the
  runner's `priv`, so a machine that runs it needs no compiler. Without a
  compiler the runner is built all the same and its machine says it has no
  shell (`LoopyardRunner.Abilities`).
  """
  use Mix.Task.Compiler

  @dir __DIR__

  # Each helper: its source and the program it becomes in `priv`.
  @helpers [{"loopyard_pty.c", "loopyard-pty"}, {"loopyard_keeper.c", "loopyard-keeper"}]

  @impl true
  def run(_args) do
    results = Enum.map(@helpers, fn {source, name} -> build(source, name) end)

    cond do
      :error in results -> {:error, []}
      :ok in results -> {:ok, []}
      true -> {:noop, []}
    end
  end

  defp build(source, name) do
    source = Path.join(@dir, "c_src/" <> source)
    target = Path.join(@dir, "priv/" <> name)

    cond do
      match?({:win32, _}, :os.type()) ->
        :noop

      not Mix.Utils.stale?([source], [target]) ->
        :noop

      cc = System.get_env("CC") || System.find_executable("cc") ->
        File.mkdir_p!(Path.dirname(target))
        libs = if match?({:unix, :linux}, :os.type()), do: ["-lutil"], else: []
        args = ["-O2", "-Wall", "-o", target <> ".new", source] ++ libs

        case System.cmd(cc, args, stderr_to_stdout: true) do
          {_, 0} ->
            File.rename!(target <> ".new", target)
            File.chmod!(target, 0o755)
            :ok

          {out, _} ->
            Mix.shell().error("Could not build #{name}: " <> out)
            :error
        end

      true ->
        Mix.shell().info("No C compiler: the runner is built without #{name}.")
        :noop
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
      # The layer under this one when a kernel runs it
      # (`LoopyardRunner.UnderKernel`): the machine's key, the server's pin
      # (`Loopyard.Pin`) and the link its software comes over.
      {:loopyard_link, path: "../kernel/link"},
      # Generic: the boot layer (`Keel.Stack`), and what is fetched in parts
      # (`Keel.Transfer`).
      {:keel, path: "../keel"},
      {:keel_link, path: "../keel/link"},
      # The link to a mothership on the same machine (`Loopyard.Wire.Shapes`).
      {:tether,
       git: "https://github.com/loopyard/tether.git",
       ref: "4576cc85710677794a9cc78c1c8acbdcbc946455"}
    ]
  end
end
