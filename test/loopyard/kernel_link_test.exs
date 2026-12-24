defmodule Loopyard.KernelLinkTest do
  # The kernel link: the server's real listener (`Loopyard.KernelLink`) and
  # a machine's kernel reduced to its link (`Loopyard.FakeKernel`), known
  # by the joined machine's own key. The kernel's own side, with a real
  # store and loader, is `keel/test`; the real kernel against this
  # listener is in `Loopyard.KernelLinkSecurityTest`.
  use Loopyard.Case, async: false

  alias Loopyard.{Bundle, FakeKernel, KernelLink, Kernels, ServerKey, Settings}
  alias Keel.Contract

  @day 86_400_000

  # A bundle of more than one part, cut as the server's is, from libraries
  # this build has: castore carries a quarter of a megabyte of certificates.
  setup_all do
    dir = Path.join(System.tmp_dir!(), "kernel-link-#{System.unique_integer([:positive])}")
    lib = &List.to_string(:code.lib_dir(&1))

    Bundle.cut(lib, dir,
      name: "test build",
      apps: [:castore, :hpax, :mint],
      start: []
    )

    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, bundle_dir: dir}
  end

  setup ctx do
    Application.put_env(:loopyard, :bundle, ctx.bundle_dir)
    on_exit(fn -> Application.delete_env(:loopyard, :bundle) end)
    :ok
  end

  defp direct, do: {"127.0.0.1", KernelLink.kernel_port()}

  defp kernel(ctx, opts \\ []) do
    peer =
      FakeKernel.dial(
        Keyword.get(opts, :at, direct()),
        Keyword.get(opts, :key, ctx.link[:key]),
        opts
      )

    on_exit(fn -> Process.alive?(peer) && Tether.stop(peer) end)
    peer
  end

  test "a kernel with nothing is offered this server's bundle, and fetches it part by part",
       ctx do
    peer = kernel(ctx)
    assert FakeKernel.up?(peer)

    assert {:ok, {:run, offer}} = FakeKernel.hello(peer)
    assert Contract.offer?(offer)
    assert offer["name"] == "test build"
    assert [layer] = offer["layers"]
    assert layer["parts"] > 1
    assert layer["needs"]["build"] == LoopyardKernel.about()["build"]

    bytes = FakeKernel.fetch(peer, offer)
    assert byte_size(bytes) == layer["size"]
    assert Keel.Transfer.sha(bytes) == layer["hash"]
    assert Keel.stack_id([layer["hash"]]) == offer["hash"]

    eventually(fn ->
      match?(
        %{connected: true, via: :direct, state: :first_boot, running: nil},
        Kernels.get(ctx.machine.id)
      )
    end)
  end

  test "keep, for a kernel running this server's bundle or a server with none", ctx do
    peer = kernel(ctx)
    assert FakeKernel.up?(peer)
    %{hash: hash, layers: [%{hash: layer}]} = Bundle.current()
    assert {:ok, :keep} = FakeKernel.hello(peer, hash, :good)

    Application.delete_env(:loopyard, :bundle)
    other = String.duplicate("a", 64)
    assert {:ok, :keep} = FakeKernel.hello(peer, other, :good)
    assert {:ok, :no_such_part} = Tether.call(peer, {:part, layer, 0})
  end

  test "what is not the contract is not understood, and nothing else is served", ctx do
    peer = kernel(ctx)
    assert FakeKernel.up?(peer)
    hash = Bundle.current().hash

    # A hello out of bounds.
    assert {:ok, :not_understood} =
             Tether.call(peer, {:hello, %{"build" => "x"}, nil, :first_boot})

    # Past the guards, the handler answers it; at them, Tether does.
    assert {:error, :not_understood} =
             Tether.call(peer, {:hello, LoopyardKernel.about(), "NOT-A-HASH", :good})

    assert {:ok, :not_understood} =
             Tether.call(peer, {:hello, LoopyardKernel.about(), nil, :whatever})

    # Parts of another bundle, past the end, or not numbered.
    assert {:ok, :no_such_part} = Tether.call(peer, {:part, String.duplicate("b", 64), 0})

    assert {:ok, :no_such_part} =
             Tether.call(peer, {:part, hd(Bundle.current().layers).hash, 1_000})

    assert {:error, :not_understood} =
             Tether.call(peer, {:part, hd(Bundle.current().layers).hash, -1})

    assert {:error, :not_understood} = Tether.call(peer, {:delete, "everything"})

    # A step out of bounds is dropped; the link stays.
    :ok = Tether.cast(peer, {:progress, {:fetching, hash, 5, 2}})
    :ok = Tether.cast(peer, {:progress, {:rolled_back, hash, nil, String.duplicate("x", 2_000)}})
    :ok = Tether.cast(peer, {:launch, :missiles})
    :ok = Tether.sync(peer)
    assert {:ok, {:run, _}} = FakeKernel.hello(peer)
    :ok = Tether.sync(peer)
    :sys.get_state(Kernels)
    assert Kernels.get(ctx.machine.id).step == nil
  end

  test "steps show on the machine, and a trial is good once its runner reaches this server",
       ctx do
    Loopyard.subscribe("machines")
    peer = kernel(ctx)
    assert FakeKernel.up?(peer)
    {:ok, {:run, %{"hash" => hash}}} = FakeKernel.hello(peer)

    :ok = Tether.cast(peer, {:progress, {:fetching, hash, 3, 12}})
    assert_receive {:machines, :kernel}, 5_000
    eventually(fn -> Kernels.get(ctx.machine.id).step == {:fetching, hash, 3, 12} end)

    # On trial: not good until the runner says it runs this bundle.
    :ok = Tether.cast(peer, {:progress, {:trial, hash}})
    eventually(fn -> Kernels.get(ctx.machine.id).state == :trial end)
    refute_receive {:kernel, {:good, _}}, 300

    Machines.learned(ctx.machine.id, &Map.put(&1, "kernel", %{"bundle" => hash}))
    assert_receive {:kernel, {:good, ^hash}}, 5_000

    :ok = Tether.cast(peer, {:progress, {:good, hash}})
    eventually(fn -> match?(%{state: :good, running: ^hash}, Kernels.get(ctx.machine.id)) end)
  end

  test "a kernel that went back is not offered the same bundle again until told", ctx do
    peer = kernel(ctx)
    assert FakeKernel.up?(peer)
    hash = Bundle.current().hash
    before = String.duplicate("c", 64)

    # It went back by itself, and said why at its hello.
    assert {:ok, {:run, _}} =
             FakeKernel.hello(peer, before, {:rolled_back, hash, "its entry raised"})

    eventually(fn ->
      match?(
        %{step: {:rolled_back, ^hash, ^before, "its entry raised"}},
        Kernels.get(ctx.machine.id)
      )
    end)

    # Told to try again: asked to say hello now, and offered it as a retry.
    assert :ok = KernelLink.retry(ctx.machine.id)
    assert_receive {:kernel, :ask_again}, 5_000
    assert {:ok, {:retry, %{"hash" => ^hash}}} = FakeKernel.hello(peer, before, :good)
    # Once.
    assert {:ok, {:run, _}} = FakeKernel.hello(peer, before, :good)
  end

  # Found with a real machine: pressed before its turn in the roll had come,
  # it was told to switch to a bundle it had never been offered, did
  # nothing, and the pass waited ten minutes for it.
  test "to switch now, one that has not fetched the bundle is offered it; one that waits is told to",
       ctx do
    peer = kernel(ctx)
    assert FakeKernel.up?(peer)
    hash = Bundle.current().hash
    assert {:ok, _} = FakeKernel.hello(peer, String.duplicate("c", 64), :good)
    eventually(fn -> Kernels.get(ctx.machine.id).connected end)

    assert :ok = KernelLink.now(ctx.machine.id)
    assert_receive {:kernel, :ask_again}, 5_000
    refute_received {:kernel, {:now, _}}

    :ok = Tether.cast(peer, {:progress, {:waiting, hash}})
    eventually(fn -> Kernels.get(ctx.machine.id).step == {:waiting, hash} end)
    assert :ok = KernelLink.now(ctx.machine.id)
    assert_receive {:kernel, {:now, ^hash}}, 5_000
  end

  test "a kernel gone is shown as away", ctx do
    peer = kernel(ctx)
    assert FakeKernel.up?(peer)
    {:ok, _} = FakeKernel.hello(peer)
    eventually(fn -> Kernels.get(ctx.machine.id).connected end)
    Tether.stop(peer)
    eventually(fn -> Kernels.get(ctx.machine.id).connected == false end, "the kernel away")
  end

  test "removing a machine whose runner is not attached closes its kernel's link, and a redial is turned away",
       ctx do
    # A machine with a kernel and no runner: nothing on the machine link to
    # be told it was removed.
    {machine, link} = joined("kernel-only-#{System.unique_integer([:positive])}")
    peer = kernel(ctx, key: link[:key])
    assert FakeKernel.up?(peer)
    {:ok, _} = FakeKernel.hello(peer)
    eventually(fn -> match?(%{connected: true}, Kernels.get(machine.id)) end, "linked")
    refute Machines.attached?(machine.id)

    ref = Tether.watch(peer)
    # The first message says how it is now.
    assert_receive {:tether, ^ref, :up}, 1_000
    removed = System.monotonic_time(:millisecond)
    :ok = Machines.remove(machine.id)
    assert_receive {:tether, ^ref, :down}, 1_000
    assert System.monotonic_time(:millisecond) - removed < 1_000

    # It dials again by itself, and its key is no one's now.
    eventually(
      fn -> match?({:ok, %{status: :down, dial_error: {:refused, _}}}, Tether.info(peer)) end,
      "the redial turned away",
      200
    )

    refute_received {:tether, ^ref, :up}
    refute match?(%{connected: true}, Kernels.get(machine.id))
  end

  test "a key no machine joined with is turned away", ctx do
    peer = kernel(ctx, key: machine_key())

    eventually(
      fn -> match?({:ok, %{dial_error: {:refused, _}}}, Tether.info(peer)) end,
      "the server refusing the kernel"
    )

    refute Kernels.get(ctx.machine.id)
  end

  describe "through the relay" do
    setup do
      on_exit(fn ->
        Settings.put("remote_place", nil)
        Settings.put("remote_paid", nil)
      end)

      Settings.put("remote_place", nil)
      Settings.put("remote_paid", nil)

      start_supervised!(%{
        id: :relayed_kernels,
        start: {KernelLink, :start_relayed, [ServerKey.certfile()]},
        type: :supervisor
      })

      {:ok, relay: {"127.0.0.1", Tether.Listener.port(KernelLink.relayed())}}
    end

    defp relayed(ctx),
      do:
        kernel(ctx,
          at: ctx.relay,
          socket: [alpn_advertised_protocols: [LoopyardLink.protocol()]]
        )

    test "a kernel is served through the relay as directly", ctx do
      peer = relayed(ctx)
      assert FakeKernel.up?(peer)
      assert {:ok, {:run, offer}} = FakeKernel.hello(peer)
      assert {:ok, {:part, 0, _}} = Tether.call(peer, {:part, hd(offer["layers"])["hash"], 0})
      eventually(fn -> match?(%{via: :relayed}, Kernels.get(ctx.machine.id)) end)
    end

    test "only while remote access is paid for", ctx do
      Settings.put("remote_place", %{
        "product" => nil,
        "until" => Loopyard.now() + @day,
        "for" => "subscriber"
      })

      refute Loopyard.Remote.Paid.machines?()
      peer = relayed(ctx)
      assert FakeKernel.up?(peer)
      assert {:ok, {:refused, "remote access is off"}} = FakeKernel.hello(peer)

      assert {:ok, :no_such_part} =
               Tether.call(peer, {:part, hd(Bundle.current().layers).hash, 0})
    end
  end
end
