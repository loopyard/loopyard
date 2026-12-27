defmodule Keel.WaysTest do
  # A link with more than one way to its mothership, each behind a small
  # proxy of this test's that can stop answering: refusing, or taking
  # connections and saying nothing, as an address of a machine that went
  # to sleep does.
  use Keel.Case, async: false

  alias Keel.Mothership.Book

  defmodule Proxy do
    @moduledoc false
    # Splices 127.0.0.1:port to `to`, while told to.
    use GenServer
    def start_link(to), do: GenServer.start_link(__MODULE__, to)
    def port(p), do: GenServer.call(p, :port)
    # :open, :shut (refused) or :silent (taken, never answered; what is
    # open already goes quiet without being closed).
    def set(p, how), do: GenServer.call(p, {:set, how})
    def dials(p), do: GenServer.call(p, :dials)

    def init(to) do
      Process.flag(:trap_exit, true)
      {:ok, l} = listen(0)
      {:ok, port} = :inet.port(l)
      how = :atomics.new(2, [])
      {:ok, accept(%{to: to, port: port, l: l, how: how, conns: []})}
    end

    defp listen(port),
      do: :gen_tcp.listen(port, [:binary, ip: {127, 0, 0, 1}, active: false, reuseaddr: true])

    defp accept(s) do
      me = self()
      %{l: l, how: how, to: to} = s
      pid = spawn_link(fn -> loop(me, l, how, to) end)
      :gen_tcp.controlling_process(l, me)
      Map.put(s, :acceptor, pid)
    end

    defp loop(me, l, how, to) do
      with {:ok, a} <- :gen_tcp.accept(l) do
        :atomics.add(how, 2, 1)

        pid =
          spawn(fn ->
            receive do: (:go -> :ok)
            {:ok, b} = :gen_tcp.connect({127, 0, 0, 1}, to, [:binary, active: false])
            one = self()
            spawn_link(fn -> pump(a, b, how) && send(one, :done) end)
            pump(b, a, how)
          end)

        :gen_tcp.controlling_process(a, pid)
        send(pid, :go)
        loop(me, l, how, to)
      end
    end

    defp pump(from, to, how) do
      if :atomics.get(how, 1) == 1 do
        Process.sleep(:infinity)
      else
        case :gen_tcp.recv(from, 0, 200) do
          {:ok, bytes} ->
            if(:atomics.get(how, 1) == 0, do: :gen_tcp.send(to, bytes)) && pump(from, to, how)

          {:error, :timeout} ->
            pump(from, to, how)

          _ ->
            :gen_tcp.close(to)
        end
      end
    end

    def handle_call(:port, _, s), do: {:reply, s.port, s}
    def handle_call(:dials, _, s), do: {:reply, :atomics.get(s.how, 2), s}

    def handle_call({:set, :shut}, _, s) do
      :gen_tcp.close(s.l)
      :atomics.put(s.how, 1, 1)
      {:reply, :ok, %{s | l: nil}}
    end

    def handle_call({:set, :silent}, _, s) do
      :atomics.put(s.how, 1, 1)
      {:reply, :ok, s}
    end

    def handle_call({:set, :open}, _, s) do
      :atomics.put(s.how, 1, 0)

      if s.l do
        {:reply, :ok, s}
      else
        {:ok, l} = listen(s.port)
        {:reply, :ok, accept(%{s | l: l})}
      end
    end

    def handle_info(_, s), do: {:noreply, s}
  end

  setup ctx do
    m = TestMothership.start(self())
    on_exit(fn -> TestMothership.stop(m) end)
    TestMothership.offer(nil)
    [a, b, relay] = for n <- 1..3, do: start_supervised!({Proxy, m.port}, id: n)
    start_supervised!({Stack, store: ctx.store, carried: carried()})
    # Quicker to notice a link gone quiet than Tether's own 45 s.
    # One node, one key, whichever way it dials.
    me = TestMothership.way(m) ++ [heartbeat_ms: 300, dead_after_ms: 900]
    way = &Keyword.put(me, :port, Proxy.port(&1))

    {:ok, m: m, a: a, b: b, relay: relay, way: way}
  end

  defp link(ways),
    do: start_supervised!({Keel.Link, protocol: "keel.test", ways: ways, return_ms: 2_000})

  defp on?(name), do: match?(%{up: true, way: ^name}, Keel.Link.info())

  defp took(fun) do
    {us, _} = :timer.tc(fun)
    div(us, 1000)
  end

  test "the address in use stops answering: the other, not the fallback, whatever the order says by then",
       ctx do
    order = :atomics.new(1, [])

    # As a runner beside it does, the list is written anew, the address
    # that last worked first, while the link is still looking.
    link(fn _ ->
      a = {"a", ctx.way.(ctx.a), within_ms: 1_500}
      b = {"b", ctx.way.(ctx.b), within_ms: 1_500}
      ways = if :atomics.get(order, 1) == 0, do: [a, b], else: [b, a]
      ways ++ [{"relay", ctx.way.(ctx.relay), fallback: true}]
    end)

    eventually(fn -> on?("a") end, "linked at a")

    for how <- [:shut, :silent] do
      Proxy.set(ctx.a, how)
      :atomics.put(order, 1, 1)
      ms = took(fn -> eventually(fn -> on?("b") end, "linked at b", 2_000) end)
      # Noticed (1.2 s at most here, and 5 s for Tether to close a TLS
      # connection nobody answers on), its own time again (1.5 s), a tick.
      IO.puts("relinked after #{how}: #{ms} ms")
      assert ms < 12_000, "#{how}: #{ms} ms"
      assert Proxy.dials(ctx.relay) == 0

      # And back the same way.
      Proxy.set(ctx.a, :open)
      Proxy.set(ctx.b, :silent)
      :atomics.put(order, 1, 0)
      eventually(fn -> on?("a") end, "linked at a again", 2_000)
      Proxy.set(ctx.b, :open)
      assert Proxy.dials(ctx.relay) == 0
    end
  end

  test "none answers: the fallback; one does again: it is taken, without a gap", ctx do
    link(fn _ ->
      [
        {"a", ctx.way.(ctx.a), within_ms: 1_000},
        {"b", ctx.way.(ctx.b), within_ms: 1_000},
        {"relay", ctx.way.(ctx.relay), fallback: true}
      ]
    end)

    eventually(fn -> on?("a") end, "linked at a")
    Proxy.set(ctx.a, :silent)
    Proxy.set(ctx.b, :shut)
    eventually(fn -> on?("relay") end, "linked through the relay", 2_000)
    assert %{"up" => true, "way" => "relay", "why" => nil} = Keel.Link.standing()

    # Still through it while neither answers, tried beside it meanwhile.
    dials = Proxy.dials(ctx.a)
    eventually(fn -> Proxy.dials(ctx.a) > dials end, "a tried beside it")
    assert on?("relay")

    # Up all the while, as the node sees it.
    Proxy.set(ctx.b, :open)

    ms =
      took(fn ->
        eventually(fn -> assert(Keel.Link.info().up) && on?("b") end, "linked at b", 2_000)
      end)

    # At worst just after a round began: 2 s, a's time and its own.
    IO.puts("back from the fallback: #{ms} ms")
    assert ms < 12_000, "#{ms} ms"
    eventually(fn -> match?([%{connected: true}], Map.values(Book.all(ctx.m.book))) end)
  end

  test "an address that is not the mothership's gets nothing, and is said", ctx do
    test = self()
    {:ok, l} = :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false])
    {:ok, port} = :inet.port(l)

    other = Tether.Authority.issue(Tether.Authority.new("x"), "x", :server, days: :never)

    spawn_link(fn ->
      {:ok, tcp} = :gen_tcp.accept(l)

      shown =
        :ssl.handshake(tcp,
          certs_keys: [%{cert: other.certificate, key: {:ECPrivateKey, other.key}}],
          versions: [:"tlsv1.3"],
          verify: :verify_peer,
          fail_if_no_peer_cert: false,
          cacerts: [],
          verify_fun: {fn _, _, s -> send(test, :shown_a_certificate) && {:valid, s} end, nil},
          log_level: :none
        )

      send(test, {:ended, elem(shown, 0)})
      Process.sleep(:infinity)
    end)

    link(fn link ->
      way = Keyword.put(ctx.way.(ctx.a), :port, port)

      held = [
        verify_fun:
          {fn _, _, _ -> Keel.Link.not_the_mothership(link, "x") && {:fail, :no} end, nil}
      ]

      [
        {"x", Keyword.update!(way, :socket, &Keyword.merge(&1, held)), within_ms: 1_000},
        {"b", ctx.way.(ctx.b), within_ms: 1_000}
      ]
    end)

    assert_receive {:ended, _}, 10_000
    eventually(fn -> (Keel.Link.standing()["why"] || "") =~ "x: what answered is not" end, "said")
    eventually(fn -> on?("b") end, "linked at b")
    refute_received :shown_a_certificate
  end
end
