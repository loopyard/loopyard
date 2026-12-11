defmodule Relay.Splice do
  @moduledoc """
  Two sockets made into one pipe: what arrives on either is written to the
  other, unread, until one closes. Each side waits for the write before it
  reads again, so a slow reader slows the sender instead of filling memory.

  A socket is `{:tcp, socket}` or `{:ssl, socket}`. The calling process must
  own both.
  """

  @doc """
  Carry bytes both ways until either side ends. `tap`, when given, is shown
  every chunk and which way it went (`:in` from `a`, `:out` from `b`): for
  showing what a relay can see, never for use in a service.
  """
  def run(a, b, tap \\ nil) do
    once(a)
    once(b)
    loop(a, b, tap)
  end

  defp loop({_, sa} = a, {_, sb} = b, tap) do
    receive do
      {kind, ^sa, data} when kind in [:tcp, :ssl] ->
        tap && tap.(:in, data)
        forward(b, data, a, a, b, tap)

      {kind, ^sb, data} when kind in [:tcp, :ssl] ->
        tap && tap.(:out, data)
        forward(a, data, b, a, b, tap)

      {closed, socket} when closed in [:tcp_closed, :ssl_closed] and socket in [sa, sb] ->
        close(a, b)

      {error, socket, _reason} when error in [:tcp_error, :ssl_error] and socket in [sa, sb] ->
        close(a, b)
    end
  end

  # Write to one side; only when that is done is the other read again.
  defp forward(to, data, from, a, b, tap) do
    case write(to, data) do
      :ok ->
        once(from)
        loop(a, b, tap)

      _ ->
        close(a, b)
    end
  end

  defp once({:tcp, socket}), do: :inet.setopts(socket, active: :once)
  defp once({:ssl, socket}), do: :ssl.setopts(socket, active: :once)

  @doc "Write to a socket of either kind."
  def write({:tcp, socket}, data), do: :gen_tcp.send(socket, data)
  def write({:ssl, socket}, data), do: :ssl.send(socket, data)

  @doc "Close both ends."
  def close(a, b) do
    shut(a)
    shut(b)
    :ok
  end

  defp shut({:tcp, socket}), do: :gen_tcp.close(socket)
  defp shut({:ssl, socket}), do: :ssl.close(socket)
end
