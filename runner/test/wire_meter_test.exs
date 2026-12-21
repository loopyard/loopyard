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

  test "a client's heartbeat figures are kept for its protocol" do
    name = "test.#{System.unique_integer([:positive])}"
    :telemetry.execute([:tether, :connection, :up], %{}, %{role: :client, name: name})

    :telemetry.execute(
      [:tether, :connection, :stats],
      %{rtt_ms: 14, bytes_in: 100, bytes_out: 200, quiet_ms: 3, up_ms: 9},
      %{role: :client, name: name, id: nil, version: 1}
    )

    assert %{stats: %{rtt_ms: 14, bytes_in: 100}, ups: 1} = WireMeter.client(name)
  end

  test "a stream a pump carries: its bytes each way and how long a send has waited" do
    stream = %Tether.Stream{peer: self(), id: 7, conn: 1}
    WireMeter.track(stream, {:port, "agent.2", 8080})
    WireMeter.counted(stream, :in, 100)
    WireMeter.counted(stream, :out, 40)
    WireMeter.sending(stream, true)
    Process.sleep(30)

    assert [%{id: 7, kind: "port", about: ["agent.2", 8080], in: 100, out: 40, waiting_ms: ms}] =
             WireMeter.streams(self())

    assert ms >= 30

    WireMeter.sending(stream, false)
    assert [%{waiting_ms: 0}] = WireMeter.streams(self())

    report = WireMeter.report(self())
    assert [%{"id" => 7, "kind" => "port", "in" => 100, "out" => 40}] = report["streams"]
    assert Loopyard.Wire.Shapes.plain?(report)

    WireMeter.untrack(stream)
    assert WireMeter.streams(self()) == []
  end
end
