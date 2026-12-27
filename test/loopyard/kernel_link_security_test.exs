defmodule Loopyard.KernelLinkSecurityTest do
  # The kernel link read off the wire, as `Loopyard.MachineLinkSecurityTest`
  # reads the machine link: the kernel's real link (`Keel.Link` as
  # `LoopyardLink` starts it, with a folder of its own) dials the server's real listeners through a
  # proxy that keeps every byte (`Loopyard.RecordingProxy`), fetches a
  # bundle named with a mark, and nothing of it may be read in what the
  # proxy kept. Then the doors that stay shut. Not async: one kernel link
  # per VM, and the app env says where its folder is.
  use Loopyard.Case, async: false

  alias Loopyard.{Bundle, KernelLink, Kernels, RecordingProxy, ServerKey}

  @mark "walrus-quinoa-4417"

  defp readable?(bytes, mark) do
    Enum.any?(
      [mark, Base.encode64(mark), Base.url_encode64(mark, padding: false)],
      &String.contains?(bytes, &1)
    )
  end

  # The TLS versions a ClientHello offers (`supported_versions`).
  defp offered(<<0x16, 0x03, _minor, _len::16, 0x01, _hlen::24, rest::binary>>) do
    <<_version::16, _random::binary-32, sid::8, _::binary-size(sid), cs::16, _::binary-size(cs),
      cm::8, _::binary-size(cm), elen::16, ext::binary-size(elen), _::binary>> = rest

    versions(ext)
  end

  defp versions(<<43::16, len::16, data::binary-size(len), _::binary>>) do
    <<n::8, list::binary-size(n)>> = data
    for <<v::16 <- list>>, do: v
  end

  defp versions(<<_type::16, len::16, _::binary-size(len), rest::binary>>), do: versions(rest)
  defp versions(<<>>), do: []

  # A kernel's folder, its key joined as a machine named with the mark,
  # holding this server's pin; and a bundle named with the mark to fetch.
  # The bundle carries an application this VM runs already, so the kernel
  # fetches all of it and then declines to mount it here.
  setup do
    home = Path.join(System.tmp_dir!(), "kernel-sec-#{System.unique_integer([:positive])}")
    File.mkdir_p!(home)
    File.write!(Path.join(home, "server-key"), ServerKey.pin())

    key = LoopyardLink.MachineKey.ensure(home)
    {:ok, machine} = join_now(Machines.invite(), "kernel-#{@mark}", key.certificate)

    dir = Path.join(home, "served")
    lib = &List.to_string(:code.lib_dir(&1))
    Bundle.cut(lib, dir, name: "build #{@mark}", apps: [:hpax], start: [])
    Application.put_env(:loopyard, :bundle, dir)

    on_exit(fn ->
      Application.delete_env(:loopyard, :bundle)
      Machines.remove(machine.id)
      File.rm_rf!(home)
    end)

    {:ok, home: home, kernel_machine: machine}
  end

  defp proxy(to) do
    proxy = start_supervised!({RecordingProxy, to}, id: make_ref())
    {proxy, RecordingProxy.address(proxy)}
  end

  # The runner's command line, as the login service keeps it: the machine
  # link one below `{host, port}`, since the kernel dials one above it
  # (`LoopyardLink.beside/1`).
  defp direct(ctx, {host, port}),
    do: Process.put(:kernel_args, ["--home", ctx.home, "--link", "#{host}:#{port - 1}"])

  defp kernel do
    args = Process.get(:kernel_args)
    # The boot layer, with no stack of its own, and the link beside it.
    start_supervised!({Keel.Stack, LoopyardKernel.stack_options(args)})
    start_supervised!({Keel.Link, LoopyardLink.options(args, LoopyardKernel.home(args))})
  end

  defp fetched_and_declined(ctx) do
    hash = Bundle.current().hash
    id = ctx.kernel_machine.id

    eventually(
      fn -> match?(%{step: {:rolled_back, ^hash, nil, _}}, Kernels.get(id)) end,
      "the kernel fetching the bundle and declining it here"
    )

    {:rolled_back, _, _, why} = Kernels.get(id).step
    assert why =~ "carries applications the kernel has"
  end

  defp nothing_readable(proxy) do
    %{up: up, down: down} = RecordingProxy.bytes(proxy)
    # The bundle crossed, down, and no run of its bytes can be found there.
    bundle = File.read!(hd(Bundle.current().layers).path)
    assert byte_size(down) > byte_size(bundle)
    sample = binary_part(bundle, div(byte_size(bundle), 2), 32)
    refute String.contains?(down, sample), "the bundle crossed in the clear"

    for {way, bytes} <- [up: up, down: down] do
      refute readable?(bytes, @mark), "the mark crossed #{way} in the clear"
    end

    for opening <- RecordingProxy.openings(proxy) do
      assert <<0x16, 0x03, _::binary>> = opening
      assert offered(opening) == [0x0304]
    end
  end

  describe "no clear text on the wire" do
    test "the kernel link, directly", ctx do
      {proxy, at} = proxy({"127.0.0.1", KernelLink.kernel_port()})
      direct(ctx, at)
      log = ExUnit.CaptureLog.capture_log(fn -> kernel() && fetched_and_declined(ctx) end)
      assert Kernels.get(ctx.kernel_machine.id).via == :direct
      nothing_readable(proxy)

      # Nothing of the machine's private key is in what was logged.
      # (The key as `:ssl` takes it: DER.)
      {:ok, %{key: der}} = LoopyardLink.MachineKey.read(ctx.home)
      sample = binary_part(der, 7, 24)

      for form <- [sample, Base.encode64(sample), Base.encode16(sample, case: :lower)],
          do: refute(String.contains?(log, form), "the machine's key is in the log")
    end

    test "the kernel link through the relay, to the relayed listener", ctx do
      start_supervised!(%{
        id: :relayed_kernels,
        start: {KernelLink, :start_relayed, [ServerKey.certfile()]},
        type: :supervisor
      })

      on_exit(fn -> Loopyard.Settings.put("remote_place", nil) end)
      Loopyard.Settings.put("remote_place", nil)
      {proxy, {host, port}} = proxy({"127.0.0.1", Tether.Listener.port(KernelLink.relayed())})
      Process.put(:kernel_args, ["--home", ctx.home, "--relay", "#{host}:#{port}"])
      ExUnit.CaptureLog.capture_log(fn -> kernel() && fetched_and_declined(ctx) end)
      assert Kernels.get(ctx.kernel_machine.id).via == :relayed
      nothing_readable(proxy)
    end
  end

  describe "doors that stay shut" do
    test "a TLS 1.2 client is refused" do
      assert {:error, _} =
               :ssl.connect(
                 {127, 0, 0, 1},
                 KernelLink.kernel_port(),
                 [versions: [:"tlsv1.2"], verify: :verify_none, log_level: :none],
                 5_000
               )
    end

    test "a client with no certificate is refused" do
      {:ok, socket} =
        :ssl.connect(
          {127, 0, 0, 1},
          KernelLink.kernel_port(),
          [
            :binary,
            active: false,
            versions: [:"tlsv1.3"],
            verify: :verify_none,
            log_level: :none
          ],
          5_000
        )

      assert {:error, _} = :ssl.recv(socket, 0, 5_000)
    end

    test "one address holds at most 16 connections; past it each is let go at once" do
      sockets =
        for _ <- 1..20 do
          {:ok, socket} =
            :gen_tcp.connect({127, 0, 0, 1}, KernelLink.kernel_port(), [:binary, active: false])

          socket
        end

      # Those past the bound are closed well before the handshake's five
      # seconds run out; the rest are still waiting for their hello.
      closed =
        Enum.count(sockets, fn socket -> :gen_tcp.recv(socket, 0, 1_500) == {:error, :closed} end)

      assert closed >= 4
      Enum.each(sockets, &:gen_tcp.close/1)
    end

    test "plain bytes to the kernel link are never answered in kind" do
      {:ok, socket} =
        :gen_tcp.connect({127, 0, 0, 1}, KernelLink.kernel_port(), [:binary, active: false])

      :ok = :gen_tcp.send(socket, "GET / HTTP/1.1\r\nHost: x\r\n\r\n")
      refute match?({:ok, "HTTP" <> _}, :gen_tcp.recv(socket, 0, 6_000))
    end

    test "with the wrong pin the kernel shows no certificate and sends no application bytes",
         ctx do
      test = self()
      impostor = Tether.Authority.new("impostor")

      {:ok, listen} =
        :ssl.listen(0, [
          :binary,
          ip: {127, 0, 0, 1},
          active: false,
          versions: [:"tlsv1.3"],
          certs_keys: [%{cert: impostor.certificate, key: {:ECPrivateKey, impostor.key}}],
          verify: :verify_peer,
          cacerts: [],
          fail_if_no_peer_cert: false,
          verify_fun: {fn _c, _e, s -> send(test, :shown_a_certificate) && {:valid, s} end, nil}
        ])

      spawn_link(fn -> accept(listen, test) end)
      {:ok, {_ip, port}} = :ssl.sockname(listen)
      direct(ctx, {"127.0.0.1", port})

      ExUnit.CaptureLog.capture_log(fn ->
        kernel()
        assert_receive :tried, 10_000
        refute_receive {:said, _}, 1_500
        stop_supervised!(Keel.Link)
      end)

      refute_received :shown_a_certificate
      refute Kernels.get(ctx.kernel_machine.id)
    end
  end

  defp accept(listen, test) do
    {:ok, socket} = :ssl.transport_accept(listen)
    send(test, :tried)

    with {:ok, tls} <- :ssl.handshake(socket, 5_000),
         {:ok, said} <- :ssl.recv(tls, 0, 3_000),
         do: send(test, {:said, said})

    accept(listen, test)
  end
end
