defmodule LoopyardKernel do
  @moduledoc """
  Loopyard's boot layer: what a machine keeps of Loopyard and never takes
  from the server while it runs. Generic Keel (`keel/`) does the work: the
  stacks of layers on disk, loading one into this VM and going back from a
  bad one. It opens no connection: the link to the server is a layer
  (`LoopyardLink`, `kernel/link`), and the runner is the layer on it. This
  module is Loopyard's choices for Keel:

    * **Where.** The runner's own folder (`~/.loopyard-runner`, or
      `--home`); Keel's store is `layers/` in it.
    * **What the layers are told.** The same command line as the runner:
      `loopyard runner start --url … --key … --link … --relay … --path …`,
      as typed once and kept by the login service. The boot layer reads
      its folder of it, and whether it is the server's own machine, and
      hands the whole line on.
    * **The first stack.** The packed program carries its own build's
      layers (`seed/0`), so a fresh machine runs at once, linked or not.
    * **What is lent.** The runtime's own libraries a layer may ask for
      (`lent/0`): on disk with the runtime, never loaded for the boot
      layer itself.

  A program from before layers kept its bundles in `kernel/`. That folder
  is left as it is until a stack here is called good, so going back to
  that program finds what it ran (`LoopyardRunner.Programs`).
  """

  # So a command the VM starts (`runner acp`) runs the same stack.
  @running_env "LOOPYARD_KERNEL_RUNS"
  @exact [:keel, :loopyard_kernel]
  @lent [:asn1, :public_key, :ssl, :inets, :sasl, :os_mon]

  @doc "The environment variable naming the stack a kernel runs."
  def running_env, do: @running_env

  @doc "What this boot layer carries (`Keel.carried/3`), worked out once."
  def carried do
    case :persistent_term.get({__MODULE__, :carried}, nil) do
      nil ->
        carried = Keel.carried(:loopyard_kernel, @exact, @lent)
        :persistent_term.put({__MODULE__, :carried}, carried)
        carried

      carried ->
        carried
    end
  end

  @doc "The apps a boot layer's build names by their modules."
  def exact, do: @exact

  @doc "The runtime's libraries it lends to layers."
  def lent, do: @lent

  @doc "What this boot layer says it is (`Keel.about/1`)."
  def about, do: Keel.about(carried())

  @doc "The folder a kernel started with `args` works out of."
  def home(args \\ []) do
    cond do
      home = flag(args, "--home") -> Path.expand(home)
      dir = Application.get_env(:loopyard_kernel, :home) -> dir
      true -> Path.join(System.user_home() || System.tmp_dir!(), ".loopyard-runner")
    end
  end

  # The layers read the line in full; here only `--name value` and
  # `--name=value` of two flags matter.
  defp flag([], _name), do: nil
  # What follows is another program's.
  defp flag(["--" | _], _name), do: nil
  defp flag([name, value | _], name), do: value

  defp flag([arg | rest], name) do
    if String.starts_with?(arg, name <> "="),
      do: String.replace_prefix(arg, name <> "=", ""),
      else: flag(rest, name)
  end

  @doc "Keel's store in `home`."
  def store(home), do: Path.join(home, "layers")

  @doc """
  The layers shipped in this program, lowest first (`priv/layers/*.layer`,
  cut by `mix package` from the same release), or none from a checkout.
  """
  def seed do
    with dir when is_list(dir) <- :code.priv_dir(:loopyard_kernel) do
      dir |> List.to_string() |> Path.join("layers/*.layer") |> Path.wildcard() |> Enum.sort()
    else
      _ -> []
    end
  end

  @doc "The options `Keel.Stack` is started with for `args`."
  def stack_options(args) do
    home = home(args)

    [
      store: store(home),
      carried: carried(),
      seed: seed(),
      # The server's own runner is offered nothing: what is in the program
      # is the server's, newer than any it ran before, so it runs first (a
      # runner that only outlived an update would run the old one).
      seed_first: flag(args, "--socket") != nil,
      running_env: @running_env,
      state_dir: home,
      log: "kernel",
      # The layers read the key, the pin and the rest themselves: they are
      # given the command line and nothing they must keep.
      context: fn _stack -> %{args: args, home: home} end
    ]
  end
end
