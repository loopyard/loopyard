defmodule Loopyard.Inference.SteeringTest do
  use ExUnit.Case, async: true
  alias Loopyard.Inference.{Reader, Session}

  test "only a capable bridge and model can enable acknowledged steering" do
    adapter = Session.integrations("codex")

    for capabilities <- [%{}, %{"steering" => false}, %{"steering" => "true"}] do
      refute :steer in Session.compose(adapter, capabilities, nil, "x", false).features
    end

    handshake = %{"steering" => true}
    assert :steer in Session.compose(adapter, handshake, nil, "x", false).features

    refute :steer in Session.compose(adapter, handshake, %{features: ["usage"]}, "x", false).features

    refute :steer in Session.compose(adapter, handshake, nil, "x", true).features

    assert :steer in Session.compose(Session.integrations("claude"), %{}, nil, "x", false).features
  end

  defp sent do
    msg = %{"type" => "user", "steer_id" => 44, "message" => %{"content" => "follow-up"}}
    {r, _} = Reader.read(%Reader{}, %{"k" => "in", "n" => 44, "x" => 9, "m" => msg, "d" => true})
    r
  end

  test "refusal returns the same row to the durable queue and blocks overtaking" do
    ack = %{
      "k" => "out",
      "m" => %{"type" => "steer_response", "of" => 44, "status" => "deferred"}
    }

    {r, _} = Reader.read(sent(), ack)
    assert r.steer_deferred
    assert %{44 => message} = r.pending
    refute Map.has_key?(message, "steer_id")
    assert {^r, []} = Reader.read(r, ack)
    {r, _} = Reader.read(r, %{"k" => "out", "m" => %{"type" => "result"}})
    refute r.steer_deferred
    assert r.pending[44] == message
  end

  test "a bridge exit recovers unwritten input but warns on ambiguous delivery" do
    exit = %{"k" => "note", "e" => "gone", "n" => 48}
    {r, _} = Reader.read(sent(), exit)
    assert r.pending[44]
    refute Map.has_key?(r.pending[44], "steer_id")
    {r, _} = Reader.read(sent(), %{"k" => "taken", "x" => 9})
    {r, ops} = Reader.read(r, exit)
    assert r.pending == %{} and r.steers == %{}
    assert Enum.any?(ops, &match?({:put, %{id: "steer:44", tone: :error}}, &1))
  end
end
