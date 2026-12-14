defmodule Loopyard.PortTakenTest do
  @moduledoc """
  A second server on a port already answering is refused, even where the
  system would let both listen: one bound to a single address takes the
  connections meant for one bound to all of them.
  """
  use ExUnit.Case, async: true

  defp lan_address do
    {:ok, ifs} = :inet.getifaddrs()

    Enum.find_value(ifs, fn {_name, opts} ->
      Enum.find_value(opts, fn
        {:addr, {a, _, _, _} = addr} when a != 127 -> addr
        _ -> nil
      end)
    end)
  end

  test "a port answering at one address of this machine is in use for all of them" do
    lan = lan_address()
    if lan == nil, do: flunk("this machine has no address but loopback")

    {:ok, socket} = :gen_tcp.listen(0, ip: lan, reuseaddr: true)
    {:ok, port} = :inet.port(socket)

    assert {:error, message} = Loopyard.Application.free({0, 0, 0, 0}, port)
    assert message =~ "already answering"

    :gen_tcp.close(socket)
    assert :ok = Loopyard.Application.free({0, 0, 0, 0}, port)
  end

  test "a port held by a listener that shares it (reuseport) is in use" do
    {:ok, socket} = :gen_tcp.listen(0, ip: {127, 0, 0, 1}, reuseport: true)
    {:ok, port} = :inet.port(socket)
    assert {:error, _} = Loopyard.Application.free({127, 0, 0, 1}, port)
    :gen_tcp.close(socket)
  end
end
