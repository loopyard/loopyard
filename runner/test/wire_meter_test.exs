defmodule LoopyardRunner.WireMeterTest do
  # What one end counts of its links: streams by the kind of their term
  # (any kind, with no change here), messages handled, a client's heartbeat
  # figures, and the report a runner sends, which is plain and small.
  use ExUnit.Case, async: false

  alias LoopyardRunner.WireMeter

  test "a stream's kind is its term's tag, and what it is for keeps only strings and numbers" do
    assert WireMeter.kind({:port, "agent.1", 3000}) == "port"
    assert WireMeter.kind({:shell, "agent.1", %{"rows" => 40}}) == "shell"
    assert WireMeter.kind(:pipe) == "pipe"
    assert WireMeter.kind("loose") == "other"

    assert WireMeter.about({:port, "agent.1", 3000}) == ["agent.1", 3000]

    assert WireMeter.about({:shell, "agent.1", %{"token" => "s3cret"}, {:key, "k"}}) == [
             "agent.1"
           ]

    assert WireMeter.about({:x, String.duplicate("a", 200)}) == [String.duplicate("a", 80)]
  end

  test "streams of a new kind are counted open and closed from Tether's events alone" do
    name = "test.#{System.unique_integer([:positive])}"
    meta = %{role: :server, name: name, id: "m1", open: :shell}

    :telemetry.execute([:tether, :stream, :open], %{count: 1}, meta)
    :telemetry.execute([:tether, :stream, :open], %{count: 1}, meta)
    assert %{"shell" => %{open: 2, closed: 0}} = WireMeter.kinds(:server, name, "m1")

    :telemetry.execute(
      [:tether, :stream, :close],
      %{duration: 1, bytes_in: 10, bytes_out: 20},
      Map.put(meta, :reason, :normal)
    )

    assert %{"shell" => %{open: 1, closed: 1, in: 10, out: 20}} =
             WireMeter.kinds(:server, name, "m1")

    for _ <- 1..3,
        do:
          :telemetry.execute(
            [:tether, :handler, :stop],
            %{duration: 1},
            %{role: :server, name: name, id: "m1", what: :cast, message: :hello}
          )

    assert WireMeter.messages(:server, name, "m1") == 3

    WireMeter.forget("m1")
    assert WireMeter.kinds(:server, name, "m1") == %{}
    assert WireMeter.messages(:server, name, "m1") == 0
  end

  test "a client's heartbeat figures are kept for its protocol, its pings with them" do
    name = "test.#{System.unique_integer([:positive])}"
    :telemetry.execute([:tether, :connection, :up], %{}, %{role: :client, name: name})

    :telemetry.execute(
      [:tether, :connection, :stats],
      %{
        rtt_ms: 14,
        answered_ms: 2_000,
        unanswered_pings: 1,
        bytes_in: 100,
        bytes_out: 200,
        quiet_ms: 3,
        up_ms: 9
      },
      %{role: :client, name: name, id: nil, version: 1}
    )

    assert %{stats: %{rtt_ms: 14, bytes_in: 100, answered_ms: 2_000, unanswered_pings: 1}, ups: 1} =
             WireMeter.client(name)
  end

  # Both sides of a link in this VM, in memory: the far side takes every
  # stream and hands it to the test, which reads it or not as it likes.
  defmodule Holder do
    @moduledoc false
    @behaviour Tether.Handler
    @impl true
    def handle_call(:ping, _peer), do: :pong
    @impl true
    def handle_stream(_open, peer) do
      {:accept,
       fn stream ->
         send(peer.assigns.test, {:held, stream, self()})

         receive do
           :done -> :ok
         end
       end}
    end
  end

  defp pair do
    at = {:wire_meter, make_ref()}
    test = self()

    {:ok, listener} =
      Tether.listen(
        transport: :memory,
        anyone: true,
        address: at,
        protocol: "wire-meter-test",
        handler: Holder,
        authenticate: fn _hello -> {:ok, "m1", %{test: test}} end
      )

    {:ok, client} =
      Tether.connect(
        transport: :memory,
        anyone: true,
        address: at,
        protocol: "wire-meter-test",
        handler: Holder,
        hello: %{},
        assigns: %{test: test}
      )

    on_exit(fn ->
      Tether.stop(client)
      Tether.stop(listener)
    end)

    ref = Tether.watch(client)
    assert_receive {:tether, ^ref, :up}, 5_000
    Tether.unwatch(ref)
    # The server's side is registered a moment after the client is up.
    [{_id, server}] = wait_for(fn -> with([] <- Tether.peers(listener), do: nil) end)
    {client, server}
  end

  test "every open stream from Tether, of any kind: the same id, kind and bytes at both ends" do
    {client, server} = pair()
    {:ok, stream} = Tether.Stream.open(client, {:port, "agent.2", 8080, %{"token" => "s3cret"}})
    assert_receive {:held, far, holder}, 5_000
    :ok = Tether.Stream.send(stream, :binary.copy("x", 10_000))
    assert read(far, 10_000) == 10_000

    assert [%{id: id, kind: "port", about: ["agent.2", 8080], out: 10_000, side: :opened}] =
             WireMeter.streams(client)

    assert [%{id: ^id, kind: "port", about: ["agent.2", 8080], in: 10_000, side: :accepted}] =
             WireMeter.streams(server)

    # A kind nobody here has heard of is a row all the same.
    {:ok, _other} = Tether.Stream.open(client, {:screen, "agent.2"})
    assert_receive {:held, _, _}, 5_000
    assert ["port", "screen"] = Enum.map(WireMeter.streams(client), & &1.kind)

    report = WireMeter.report(client)

    assert [%{"id" => ^id, "kind" => "port", "out" => 10_000}, %{"kind" => "screen"}] =
             report["streams"]

    assert report["machine"]["unanswered_pings"] == 0
    assert Loopyard.Wire.Shapes.plain?(report)
    refute inspect(report) =~ "s3cret"
    send(holder, :done)
  end

  test "a send held up by a reader that does not read shows how long it has waited" do
    {client, _server} = pair()
    {:ok, stream} = Tether.Stream.open(client, {:port, "agent.2", 8080})
    assert_receive {:held, _far, holder}, 5_000

    # More than the window: the far side reads nothing, so the send waits on credit.
    Task.start(fn -> Tether.Stream.send(stream, :binary.copy("y", 8_000_000), :infinity) end)

    assert [%{waiting_ms: ms}] =
             wait_for(fn ->
               case WireMeter.streams(client) do
                 [%{waiting_ms: ms}] = rows when ms >= 300 -> rows
                 _ -> nil
               end
             end)

    assert ms >= 300
    send(holder, :done)
  end

  test "a connection that cannot say has no rows (nil), and the old pump calls do nothing" do
    stream = %Tether.Stream{peer: self(), id: 7, conn: 1}
    assert WireMeter.track(stream, {:port, "agent.2", 8080}) == :ok
    assert WireMeter.counted(stream, :in, 100) == :ok
    assert WireMeter.sending(stream, true) == :ok
    assert WireMeter.untrack(stream) == :ok
    dead = spawn(fn -> :ok end)
    Process.sleep(10)
    assert WireMeter.streams(dead) == nil
    assert WireMeter.report(dead)["streams"] == []
  end

  # Reads until `left` bytes have come: one `recv/2` may give a part of
  # what was sent.
  defp read(_stream, left) when left <= 0, do: 0

  defp read(stream, left) do
    {:ok, bytes} = Tether.Stream.recv(stream, 5_000)
    byte_size(bytes) + read(stream, left - byte_size(bytes))
  end

  defp wait_for(fun, tries \\ 200) do
    case fun.() do
      nil when tries > 0 ->
        Process.sleep(25)
        wait_for(fun, tries - 1)

      nil ->
        flunk("never became true")

      value ->
        value
    end
  end
end
