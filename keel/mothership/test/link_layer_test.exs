defmodule Keel.LinkLayerTest do
  # The trap: the link is a layer, so a bad one cuts the node off from what
  # could fix it. A VM of its own holding only the boot layer (Keel, Elixir
  # and OTP: no Tether, no link), its link a layer over a real mothership
  # here, offered links that crash, hang, or run and never link.
  use Keel.Case, async: false

  @moduletag :capture_log
  @moduletag timeout: 300_000

  @lent [:ssl, :public_key, :asn1]

  setup ctx do
    m = TestMothership.start(self(), healthy: true)
    on_exit(fn -> TestMothership.stop(m) end)

    # The node's key, which it keeps from one link to the next.
    id = Tether.Authority.issue(Tether.Authority.new("node"), "node", :client, days: :never)
    pem = Path.join(ctx.root, "node.pem")
    File.write!(pem, Tether.Authority.to_pem(id))
    {:ok, m: m, pem: pem, id: :crypto.hash(:sha256, id.certificate)}
  end

  # A link layer: Tether, Keel's link and a host's part of it, whose
  # `enter/1` does what `mode` says.
  defp link(ctx, mode) do
    app = Path.join(ctx.out, "#{mode}/demo_link")
    File.mkdir_p!(Path.join(app, "ebin"))

    enter =
      case mode do
        "crash" -> ~s|raise "no"|
        "hang" -> "Process.sleep(:infinity)"
        "mute" -> ":ok"
        _ -> "start()"
      end

    File.write!(Path.join(app, "demo_link.ex"), """
    defmodule DemoLink do
      use Application
      def start(_, _), do: Supervisor.start_link([], strategy: :one_for_one, name: DemoLink.Sup)
      def mode, do: #{inspect(mode)}
      def enter(_context), do: #{enter}

      def start do
        {:ok, _} = Supervisor.start_child(DemoLink.Sup, {Keel.Link, protocol: "keel.test", ways: &ways/1, again_ms: 500})
        :ok
      end

      def ways(_link) do
        {:ok, id} = Tether.Authority.from_pem(File.read!(#{inspect(ctx.pem)}))

        [
          main: [
            transport: :tls, host: "127.0.0.1", port: #{ctx.m.port}, anyone: true,
            backoff_ms: {100, 500},
            socket: [
              certs_keys: [%{cert: id.certificate, key: {:ECPrivateKey, id.key}}],
              verify: :verify_peer, cacerts: [],
              verify_fun: {fn _, _, s -> {:valid, s} end, nil},
              server_name_indication: :disable
            ]
          ]
        ]
      end
    end
    """)

    paths = Enum.flat_map(:code.get_path(), &["-pa", List.to_string(&1)])
    ebin = Path.join(app, "ebin")

    {out, status} =
      System.cmd("elixirc", ["-o", ebin] ++ paths ++ [Path.join(app, "demo_link.ex")],
        stderr_to_stdout: true
      )

    assert status == 0, out

    spec =
      {:application, :demo_link,
       [
         vsn: ~c"0.1.0",
         modules: [DemoLink],
         applications: [:kernel, :stdlib, :elixir, :keel, :keel_link, :tether],
         mod: {DemoLink, []}
       ]}

    File.write!(Path.join(ebin, "demo_link.app"), :io_lib.format(~c"~p.~n", [spec]))

    lib = fn
      :demo_link -> app
      app -> List.to_string(:code.lib_dir(app))
    end

    Keel.Bundle.cut(lib, Path.join(ctx.out, "#{mode}.layer"),
      kernel: :keel,
      exact: [:keel],
      runtime: @lent,
      root: :demo_link,
      enter: "Elixir.DemoLink",
      name: "link-" <> mode
    )
  end

  defp app(ctx, link, name),
    do: TestBundles.demo("good", ctx.out, name: name, below: [link], runtime: @lent)

  # A VM with the boot layer and nothing else of ours.
  defp node(ctx, opts) do
    ebins =
      for app <- [:keel, :elixir, :logger],
          do: [~c"-pa", :code.lib_dir(app) ++ ~c"/ebin"]

    {:ok, vm, _} =
      :peer.start(%{connection: :standard_io, args: Enum.concat(ebins), wait_boot: 60_000})

    on_exit(fn ->
      try do
        :peer.stop(vm)
      catch
        :exit, _ -> :ok
      end
    end)

    {:ok, _} = :peer.call(vm, :application, :ensure_all_started, [:logger])
    refute :peer.call(vm, :code, :which, [Tether]) |> is_list()
    refute :peer.call(vm, :code, :which, [Keel.Link]) |> is_list()
    carried = :peer.call(vm, Keel, :carried, [:keel, [:keel], @lent])

    spec = %{
      id: Stack,
      start:
        {Stack, :start_link,
         [[store: ctx.store, carried: carried, start_ms: 20_000, settle_ms: 500] ++ opts]}
    }

    {:ok, _} = :peer.call(vm, :supervisor, :start_child, [:kernel_safe_sup, spec])
    vm
  end

  defp heard(pattern_fun, ms \\ 60_000) do
    receive do
      {:kernel, _, kernel} -> if pattern_fun.(kernel), do: kernel, else: heard(pattern_fun, ms)
    after
      ms -> flunk("the mothership never heard it")
    end
  end

  test "a link that does not link is gone back from with the mothership out of reach of it; " <>
         "one that does is taken",
       ctx do
    first = link(ctx, "first")
    one = app(ctx, first, "one")
    vm = node(ctx, seed: one.files, gate_ms: 8_000)
    hash = one.hash
    heard(&match?(%{connected: true, running: ^hash}, &1))
    assert :peer.call(vm, DemoLink, :mode, []) == "first"

    for {mode, said} <- [
          {"crash", "link-crash: its entry raised RuntimeError"},
          {"mute", "it did not prove itself within 8 s"},
          {"hang", "link-hang: it did not start within 20 s"}
        ] do
      bad = app(ctx, link(ctx, mode), "on-" <> mode)
      TestMothership.offer(bad.files)
      Keel.Mothership.ask_again(ctx.m.book, ctx.id)
      id = bad.hash

      kernel = heard(&(match?({:rolled_back, ^id, _, _}, &1.step) and &1.connected))
      assert {:rolled_back, ^id, ^hash, why} = kernel.step
      assert why =~ said
      # Told by the good link, back in its place by itself.
      assert :peer.call(vm, DemoLink, :mode, []) == "first"
      assert :peer.call(vm, Stack, :info, []).running == hash
      assert kernel.running == hash
      # Its layers are not kept.
      refute Store.dir(ctx.store, List.first(Keel.Bundle.read(bad.files).layers).hash)
             |> File.exists?()
    end

    # A Tether of its own in it, in effect: another link layer that works.
    second = app(ctx, link(ctx, "second"), "two")
    TestMothership.offer(second.files)
    Keel.Mothership.ask_again(ctx.m.book, ctx.id)
    id = second.hash
    kernel = heard(&match?(%{step: {:good, ^id}, connected: true}, &1))
    assert kernel.running == id
    assert :peer.call(vm, DemoLink, :mode, []) == "second"
    # What happened while its link was out was told once it was back.
    assert Enum.any?(kernel.history, &match?(%{step: {:trial, ^id}}, &1))
    st = Store.state(ctx.store)
    assert {st["good"], st["previous"]} == {id, hash}
  end
end
