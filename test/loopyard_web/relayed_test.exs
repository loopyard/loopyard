defmodule LoopyardWeb.RelayedTest do
  use ExUnit.Case, async: true

  import Phoenix.ConnTest

  alias LoopyardWeb.{Relayed, Remote}

  test "a request is through the relay only when the relay's own listener marked it" do
    plain = build_conn(:get, "/")
    refute Remote.relayed?(plain)

    assert plain |> Relayed.mark() |> Remote.relayed?()
  end

  test "a visitor cannot mark a request themselves, nor unmark one" do
    forged = build_conn(:get, "/") |> Plug.Conn.put_req_header("x-loopyard-relayed", "guess")
    refute Remote.relayed?(forged)

    # Whatever the visitor sent under that name is replaced by the listener.
    assert forged |> Relayed.mark() |> Remote.relayed?()
    assert [_one] = forged |> Relayed.mark() |> Plug.Conn.get_req_header("x-loopyard-relayed")
  end
end
