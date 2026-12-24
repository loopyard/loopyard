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

  `cut`, when given, ends each side instead of a close when either side
  ended in error (a reset, seen on a socket opened with `show_econnreset:
  true`), so a reader of the other side sees a transfer that broke, never
  a whole one.
  """
  def run(a, b, tap \\ nil, cut \\ nil) do
    once(a)
    once(b)
    # Told when the program it runs in has new code (`Loopyard.Deploy.Loop`):
    # a pipe can be up for days.
    Process.put(:loopyard_loop, true)
    loop(a, b, {tap, cut})
  end

  @doc false
  def loop({_, sa} = a, {_, sb} = b, {tap, cut} = how) do
    receive do
      :new_code ->
        __MODULE__.loop(a, b, how)

      {kind, ^sa, data} when kind in [:tcp, :ssl] ->
        tap && tap.(:in, data)
        forward(b, data, a, a, b, how)

      {kind, ^sb, data} when kind in [:tcp, :ssl] ->
        tap && tap.(:out, data)
        forward(a, data, b, a, b, how)

      {closed, socket} when closed in [:tcp_closed, :ssl_closed] and socket in [sa, sb] ->
        close(a, b)

      {error, socket, _reason} when error in [:tcp_error, :ssl_error] and socket in [sa, sb] ->
        if cut, do: Enum.each([a, b], cut), else: close(a, b)
        :ok
    end
  end

  # Write to one side; only when that is done is the other read again.
  defp forward(to, data, from, a, b, how) do
    case write(to, data) do
      :ok ->
        once(from)
        loop(a, b, how)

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
