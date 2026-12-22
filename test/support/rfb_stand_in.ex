defmodule Loopyard.RfbStandIn do
  @moduledoc """
  A stand-in for macOS Screen Sharing in tests: a listener on this Mac's
  loopback that says the RFB version banner Apple's server says
  (`RFB 003.889`), then echoes everything it is sent. It tells `owner`
  `{:stand_in, :connected}` and `{:stand_in, :closed}` for each
  connection. Point a machine's runner at it with
  `:loopyard_runner, :machine_ports` (`%{"screen" => port}`).
  """

  @banner "RFB 003.889\n"

  def banner, do: @banner

  @doc "Start one for `owner`: `{port, pid}`. Killing `pid` stops it."
  def start(owner \\ self()) do
    {:ok, listener} =
      :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false, reuseaddr: true])

    {:ok, port} = :inet.port(listener)
    pid = spawn(fn -> accept(listener, owner) end)
    :ok = :gen_tcp.controlling_process(listener, pid)
    {port, pid}
  end

  defp accept(listener, owner) do
    case :gen_tcp.accept(listener) do
      {:ok, c} ->
        send(owner, {:stand_in, :connected})
        echo = spawn(fn -> receive(do: (:go -> serve(c, owner))) end)
        :gen_tcp.controlling_process(c, echo)
        send(echo, :go)
        accept(listener, owner)

      _ ->
        :ok
    end
  end

  defp serve(c, owner) do
    :gen_tcp.send(c, @banner)
    echo(c, owner)
  end

  defp echo(c, owner) do
    case :gen_tcp.recv(c, 0) do
      {:ok, bytes} ->
        :gen_tcp.send(c, bytes)
        echo(c, owner)

      _ ->
        send(owner, {:stand_in, :closed})
    end
  end
end
