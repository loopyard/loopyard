defmodule LoopyardKernelTest do
  # Loopyard's choices for Keel's boot layer: where its files are, what it
  # reads of the command line, and what is in it. Keel itself is tested
  # standing alone (`keel/test`, `keel/mothership/test`), the link in `link/test`.
  use LoopyardKernel.Case, async: true

  # Its program is the server's, replaced at every deploy, and it is
  # offered nothing: what the program carries is the newest, so it runs
  # first, never an older stack kept from the build before.
  test "the server's own runner runs its program's stack first; a machine its last good",
       %{home: home} do
    assert LoopyardKernel.stack_options(["--home", home, "--socket", "/tmp/s"])[:seed_first]
    refute LoopyardKernel.stack_options(["--home", home, "--link", "h:1"])[:seed_first]
  end

  test "the layers are given the command line and nothing they must keep", %{home: home} do
    args = ["--home", home, "--link", "h:4042", "--path", "/tmp"]
    opts = LoopyardKernel.stack_options(args)
    assert opts[:store] == Path.join(home, "layers")
    assert opts[:state_dir] == home
    assert opts[:context].("hash") == %{args: args, home: home}
  end

  test "its folder, however the flag is written, and never from another program's arguments", %{
    home: home
  } do
    assert LoopyardKernel.home(["--url", "x", "--home", home]) == home
    assert LoopyardKernel.home(["--name=-m", "--home=" <> home]) == home
    default = Path.join(System.user_home!(), ".loopyard-runner")
    assert LoopyardKernel.home([]) == default
    assert LoopyardKernel.home(["--cwd", "/", "--", "tool", "--home", home]) == default
  end

  # What is in the boot layer is what a machine takes a new program for.
  # Anything added here is a thing that can never change without one:
  # nothing that opens a connection, and nothing of the runner's.
  test "the boot layer is the runtime, Elixir and Keel, and no more" do
    carried = LoopyardKernel.carried()

    assert for(
             {app, mods} <- carried.exact,
             do: {app, mods |> Enum.map(&elem(&1, 0)) |> Enum.sort()}
           ) ==
             [
               loopyard_kernel: [LoopyardKernel, LoopyardKernel.Application, LoopyardKernel.Case],
               keel: [Keel, Keel.Loader, Keel.Local, Keel.Stack, Keel.State, Keel.Store]
             ]

    own = for {app, _} <- carried.versions, app not in LoopyardKernel.lent(), do: app
    assert Enum.sort(own) == [:compiler, :crypto, :elixir, :kernel, :logger, :stdlib]
    assert Enum.all?(LoopyardKernel.lent(), &(carried.versions[&1] != "missing"))
  end
end
