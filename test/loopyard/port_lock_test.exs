defmodule Loopyard.PortLockTest do
  @moduledoc "Two Loopyards never share a port, whatever their homes, even starting at once."
  use ExUnit.Case, async: true

  alias Loopyard.PortLock

  defp port do
    {:ok, s} = :gen_tcp.listen(0, [])
    {:ok, port} = :inet.port(s)
    :gen_tcp.close(s)
    port
  end

  # Another Loopyard is another program: a separate holder that is not
  # this test's registered one.
  defp elsewhere(port) do
    parent = self()

    spawn(fn ->
      result = :gen_tcp.listen(port, [:inet6, ip: {0, 0, 0, 0, 0, 0, 0, 1}, reuseport: true])
      send(parent, {:elsewhere, result})
      Process.sleep(:infinity)
    end)

    receive do
      {:elsewhere, result} -> result
    end
  end

  test "held, the port is refused to any other, even one asking to share it" do
    port = port()
    assert :ok = PortLock.hold(port)
    assert PortLock.held?(port)
    assert {:error, :eaddrinuse} = elsewhere(port)
    PortLock.release(port)
    refute PortLock.held?(port)
  end

  test "many starting at once: exactly one holds it" do
    port = port()

    parent = self()

    # Each holds on to what it got until all have tried, as a program would.
    for _ <- 1..20 do
      spawn(fn ->
        r = :gen_tcp.listen(port, [:inet6, ip: {0, 0, 0, 0, 0, 0, 0, 1}, reuseaddr: false])
        send(parent, {:tried, r})
        Process.sleep(:infinity)
      end)
    end

    results = for _ <- 1..20, do: receive(do: ({:tried, r} -> r))
    assert Enum.count(results, &match?({:ok, _}, &1)) == 1
  end

  test "a port another Loopyard holds is said to be held, not started on" do
    port = port()
    {:ok, _} = elsewhere_exclusive(port)
    assert {:error, message} = PortLock.hold(port)
    assert message =~ "held by another Loopyard"
  end

  defp elsewhere_exclusive(port) do
    parent = self()

    spawn(fn ->
      send(parent, {:held, :gen_tcp.listen(port, [:inet6, ip: {0, 0, 0, 0, 0, 0, 0, 1}])})
      Process.sleep(:infinity)
    end)

    receive do
      {:held, r} -> r
    end
  end
end
