defmodule LoopyardRunner.Forward do
  @moduledoc """
  One TCP connection carried as a Tether stream (`Tether.Stream`), the
  same at both ends: at the mothership the connection the door made for a
  visitor (`Loopyard.Ports`), at the runner the one it made to the dev
  server on the machine's loopback (`LoopyardRunner.Ports`).

  The stream rides the link the runner is attached by, inside its TLS (or
  the socket file on one machine), so nothing new is dialled and nothing
  is proven twice. Tether holds each direction to a window the reader
  opens as it reads, so a slow reader at one end makes the other end wait,
  and nothing piles up in between; a call or a cast on the same link waits
  behind at most one 64 KB slice of it.

  Each direction ends by itself: what the socket's peer stops sending ends
  the stream's direction (`Tether.Stream.close/1`), and the stream's end is
  a half-close of the socket (`:gen_tcp.shutdown(socket, :write)`), so the
  socket is opened with `exit_on_close: false`. Anything else (a reset, a
  socket error, the link gone) ends both at once.
  """

  alias Tether.Stream

  @doc """
  The options a socket carried this way is opened or accepted with:
  passive, binary, and still writable after its peer half-closed.
  """
  def options, do: [:binary, active: false, exit_on_close: false, nodelay: true]

  @doc """
  Carry bytes between `socket` and `stream` both ways until both
  directions have ended, then close the socket. Run by the stream's owner,
  which also controls the socket; returns when it is over.
  """
  def both(socket, stream) do
    sending = Task.async(fn -> up(socket, stream) end)
    down(socket, stream)
    Task.await(sending, :infinity)
    :gen_tcp.close(socket)
    :ok
  end

  # The socket's bytes into the stream, until its peer stops sending.
  defp up(socket, stream) do
    case :gen_tcp.recv(socket, 0) do
      {:ok, bytes} ->
        case Stream.send(stream, bytes, :infinity) do
          :ok -> up(socket, stream)
          {:error, _over} -> :ok
        end

      {:error, :closed} ->
        Stream.close(stream)

      {:error, _reset} ->
        Stream.reset(stream, :reset)
    end
  end

  # The stream's bytes onto the socket, until the other end closes its
  # direction (a half-close here) or the stream ends some other way (the
  # socket closed, which ends the other direction's read too).
  defp down(socket, stream) do
    case Stream.recv(stream, :infinity) do
      {:ok, bytes} ->
        case :gen_tcp.send(socket, bytes) do
          :ok ->
            down(socket, stream)

          {:error, _closed} ->
            Stream.reset(stream, :closed)
            :gen_tcp.close(socket)
        end

      :eof ->
        :gen_tcp.shutdown(socket, :write)

      {:error, _reset} ->
        cut(socket)
    end
  end

  # The stream ended without its other end closing it (a reset, the link
  # gone): the socket is cut, not closed, so whoever is reading it sees a
  # transfer that broke and never takes it for a whole one.
  defp cut(socket) do
    :inet.setopts(socket, linger: {true, 0})
    :gen_tcp.close(socket)
  end
end
