defmodule Loopyard.KernelNotKnownTest do
  # A machine's kernel (`Keel.Node` as `LoopyardKernel` starts it, with a
  # folder of its own) against the server's real kernel link, through a
  # proxy that counts its connections (`Loopyard.RecordingProxy`): a key
  # this server no longer knows is said once and dialed again only every
  # five minutes; a known one comes back within seconds after the server's
  # listener starts again. Not async: one kernel per VM.
  use Loopyard.Case, async: false

  import ExUnit.CaptureLog
  alias Loopyard.{KernelLink, Kernels, RecordingProxy, ServerKey}

  @said "does not know this Mac's key"

  setup do
    home = Path.join(System.tmp_dir!(), "kernel-known-#{System.unique_integer([:positive])}")
    File.mkdir_p!(home)
    File.write!(Path.join(home, "server-key"), ServerKey.pin())
    key = LoopyardKernel.MachineKey.ensure(home)
    {:ok, machine} = join_now(Machines.invite(), "kernel-known", key.certificate)

    proxy = start_supervised!({RecordingProxy, {"127.0.0.1", KernelLink.kernel_port()}})
    {host, port} = RecordingProxy.address(proxy)

    on_exit(fn ->
      Machines.remove(machine.id)
      File.rm_rf!(home)
    end)

    # The runner's command line: the machine link one below the proxy, since
    # the kernel dials one above it (`LoopyardKernel.beside/1`).
    {:ok,
     kernel_machine: machine,
     proxy: proxy,
     args: ["--home", home, "--url", "https://studio.test:4040", "--link", "#{host}:#{port - 1}"]}
  end

  defp kernel(ctx), do: start_supervised!({Keel.Node, LoopyardKernel.node_options(ctx.args)})
  defp dials(ctx), do: length(RecordingProxy.openings(ctx.proxy))

  defp waits_unknown(what),
    do: eventually(fn -> Keel.Node.info().unknown == :waiting end, what)

  defp linked(ctx, what) do
    id = ctx.kernel_machine.id
    eventually(fn -> match?(%{connected: true}, Kernels.get(id)) end, what)
  end

  test "a removed machine's kernel says so once, then dials only every five minutes", ctx do
    Machines.remove(ctx.kernel_machine.id)

    log =
      capture_log(fn ->
        kernel(ctx)
        waits_unknown("the kernel told its key is not known")
        assert :sys.get_state(Keel.Node).unknown_ms == 5 * 60_000
        before = dials(ctx)
        # Refused before the way's own backoff (0.5 to 5 s) dialed much again.
        assert before in 1..3

        # Where it dialed every 0.5 to 5 s for ever, it now dials nothing.
        Process.sleep(8_000)
        assert dials(ctx) == before
        refute Keel.Node.info().up

        # The five minutes over: one ask, refused again, and nothing more said.
        send(Keel.Node, {:knock, :direct})
        eventually(fn -> dials(ctx) > before end, "the kernel asking again")
        waits_unknown("the kernel waiting again")
      end)

    assert length(String.split(log, @said)) == 2
    assert log =~ "The Loopyard at studio.test does not know this Mac's key"
    refute log =~ "waiting to hear"
    refute Kernels.get(ctx.kernel_machine.id)
  end

  test "removed while attached, then started again with its old key: the same", ctx do
    kernel(ctx)
    linked(ctx, "the kernel linked")

    # Removed: the program stops (the runner hears it, `LoopyardRunner.Program`)
    # and forgets the key; someone puts the key back and starts it again.
    Machines.remove(ctx.kernel_machine.id)
    stop_supervised!(Keel.Node)

    log =
      capture_log(fn ->
        kernel(ctx)
        waits_unknown("the kernel told its key is not known")
        before = dials(ctx)
        Process.sleep(6_000)
        assert dials(ctx) == before
      end)

    assert length(String.split(log, @said)) == 2
  end

  test "a known kernel is back within seconds after the server's listener starts again", ctx do
    kernel(ctx)
    linked(ctx, "the kernel linked")
    peer = :sys.get_state(Keel.Node).peer
    {:ok, %{connections: was}} = Tether.info(peer)

    # The listener and every connection it holds go, and it starts again.
    listener = KernelLink.network()

    capture_log(fn ->
      Process.exit(listener, :kill)
      eventually(fn -> KernelLink.network() not in [nil, listener] end, "the listener back")
    end)

    back = System.monotonic_time(:millisecond)

    eventually(
      fn -> match?({:ok, %{status: :up, connections: n}} when n > was, Tether.info(peer)) end,
      "the kernel linked again",
      400
    )

    # Its backoff is 0.5 to 5 s; never the five minutes of a key not known.
    assert System.monotonic_time(:millisecond) - back < 7_000
    assert Keel.Node.info().unknown == false
    linked(ctx, "the kernel shown linked again")
  end
end
