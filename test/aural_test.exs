defmodule AuralTest do
  use ExUnit.Case, async: false
  import Plug.Test

  alias Aural.{Channel, Synth}

  test "a chunk is two bytes a sample, never clipped, and louder when busy" do
    {quiet, state} = Synth.chunk(Synth.new(), 6000, 0.0)
    assert byte_size(quiet) == 12_000 and state.n == 6000

    busy = Enum.reduce(1..40, Synth.new(), fn _, s -> s |> Synth.chunk(6000, 1.0) |> elem(1) end)
    assert_in_delta busy.level, 1.0, 0.02

    peak = for <<v::signed-little-16 <- quiet>>, reduce: 0, do: (acc -> max(acc, abs(v)))
    assert peak > 500 and peak < 32_767
  end

  test "a listener is given ten seconds to start on, then the sound as it is made" do
    task =
      Task.async(fn ->
        start = Channel.listen()
        assert byte_size(start) == 480_000
        assert_receive {:aural, pcm}, 1_000
        byte_size(pcm)
      end)

    assert Task.await(task) == 12_000
    Process.sleep(50)
    assert Aural.listeners() == 0
  end

  test "the page has a player and no script; the stream starts as a WAV" do
    conn = Aural.Plug.call(%{conn(:get, "/") | script_name: ["aural"]}, [])
    assert conn.status == 200
    assert conn.resp_body =~ ~s(<audio controls loop preload="none" src="/aural/stream.wav">)
    refute conn.resp_body =~ "<script"

    assert <<"RIFF", _::32, "WAVEfmt ", 16::little-32, 1::little-16, 1::little-16,
             24_000::little-32, _::binary>> = Aural.Plug.header()

    assert byte_size(Aural.Plug.header()) == 44

    # Safari asks for the first two bytes before it will play anything.
    probe = conn(:get, "/stream.wav") |> Plug.Conn.put_req_header("range", "bytes=0-1")
    probe = Aural.Plug.call(probe, [])
    assert probe.status == 206 and probe.resp_body == "RI"
    assert ["bytes 0-1/86400044"] = Plug.Conn.get_resp_header(probe, "content-range")

    # A part of the file is that many bytes and no more.
    part = conn(:get, "/stream.wav") |> Plug.Conn.put_req_header("range", "bytes=40-1043")
    part = Aural.Plug.call(part, [])
    assert part.status == 206 and byte_size(part.resp_body) == 1004

    # Safari reads the end before the start: silence, at once.
    last = conn(:get, "/stream.wav") |> Plug.Conn.put_req_header("range", "bytes=86359040-")
    last = Aural.Plug.call(last, [])
    assert last.status == 206 and last.resp_body == :binary.copy(<<0>>, 41_004)
    assert Aural.Plug.call(conn(:get, "/nope"), []).status == 404
  end

  test "how busy the agents are is a number from 0 to 1" do
    assert Loopyard.Agents.busy() >= 0.0 and Loopyard.Agents.busy() <= 1.0
  end
end
