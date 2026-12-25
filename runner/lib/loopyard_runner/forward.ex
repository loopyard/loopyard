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
  socket error, the link gone) ends both at once, the socket cut (`cut/1`).

  Who ends the socket is a process of its own (`keep/3`). The one that
  carries the stream is Tether's to stop: at once when the link goes, and
  five seconds after a reset. A socket goes with the process that has it,
  closed as if all had been said, and a transfer cut short would look
  whole. So the socket is the keeper's from the start, and it closes it
  plainly only once it is told that all of what was for it was said; however
  else the carrier goes, the socket is cut.
  """

  alias Tether.Stream

  @doc """
  The options a socket carried this way is opened or accepted with:
  passive, binary, and still writable after its peer half-closed.
  """
  def options, do: [:binary, active: false, exit_on_close: false, nodelay: true]

  # A connection can be up for days. Whatever waits on it waits this long at
  # most and goes round by its module's name, so it moves to new code when
  # the server it runs in takes some (`Loopyard.Deploy`).
  @wait_ms 2_000

  @doc """
  Carry bytes between `socket` and `stream` both ways until both
  directions have ended, then close the socket. Run by the stream's owner,
  which also controls the socket, and gives it up; returns when it is over.

  What it carries, its bytes and how long a send waits for the other
  side's room are Tether's to say (`Tether.streams/1`, shown on the
  machine page's Wire section): nothing here counts them. A third
  argument (the term it was opened with, from when this counted) is
  ignored.
  """
  def both(socket, stream, _open \\ nil) do
    carrier = self()
    keeper = spawn(fn -> kept(socket, carrier) end)
    :ok = :gen_tcp.controlling_process(socket, keeper)
    send(keeper, {:yours, carrier})
    sending = Task.async(__MODULE__, :up, [socket, stream])

    case down(socket, stream) do
      # What is left is the socket's own direction, until its peer stops.
      :whole ->
        send(keeper, {:whole, carrier})
        over(sending)

      :cut ->
        :ok
    end

    send(keeper, {:over, carrier})
    :ok
  end

  # The process that has the socket. Its carrier says once all that was for
  # it is said, and when it is done; or is gone without a word.
  defp kept(socket, carrier) do
    watch = Process.monitor(carrier)

    receive do
      {:yours, ^carrier} -> :ok
      {:DOWN, ^watch, _, _, _} -> send(self(), {:over, carrier})
    end

    keep(socket, carrier, watch, false)
  end

  # Longer than whoever waits for `cut/1` would: nobody waits for this.
  @stall_ms 60_000

  @doc false
  def keep(socket, carrier, watch, whole?) do
    receive do
      {:whole, ^carrier} -> keep(socket, carrier, watch, true)
      {:over, ^carrier} -> let_go(socket, whole?)
      {:DOWN, ^watch, _, _, _} -> let_go(socket, whole?)
    after
      @wait_ms -> __MODULE__.keep(socket, carrier, watch, whole?)
    end
  end

  defp let_go(socket, true), do: :gen_tcp.close(socket)
  defp let_go(socket, false), do: cut(socket, @stall_ms)

  @doc false
  # The socket's bytes into the stream, until its peer stops sending. A
  # send returns once the other side has room for it.
  def up(socket, stream) do
    case :gen_tcp.recv(socket, 0, @wait_ms) do
      {:ok, bytes} ->
        case Stream.send(stream, bytes, :infinity) do
          :ok ->
            up(socket, stream)

          {:error, _over} ->
            :ok
        end

      {:error, :timeout} ->
        __MODULE__.up(socket, stream)

      {:error, :closed} ->
        Stream.close(stream)

      {:error, _reset} ->
        Stream.reset(stream, :reset)
    end
  end

  @doc false
  # The stream's bytes onto the socket, until the other end closes its
  # direction (`:whole`: a half-close here) or the stream ends some other way
  # (`:cut`).
  def down(socket, stream) do
    case Stream.recv(stream, @wait_ms) do
      {:ok, bytes} ->
        case :gen_tcp.send(socket, bytes) do
          :ok ->
            down(socket, stream)

          {:error, _closed} ->
            Stream.reset(stream, :closed)
            :cut
        end

      {:error, :timeout} ->
        __MODULE__.down(socket, stream)

      :eof ->
        :gen_tcp.shutdown(socket, :write)
        :whole

      {:error, _reset} ->
        :cut
    end
  end

  @doc false
  def over(sending) do
    if Task.yield(sending, @wait_ms), do: :ok, else: __MODULE__.over(sending)
  end

  @doc """
  End `socket` so whoever reads it sees a transfer that broke, never a
  whole one: a reset (linger 0). Used when a stream ends without its
  other end closing it (a reset, the link gone), and by the door
  (`Loopyard.Ports.Door`) for the visitor's connection.

  A reset is one packet, sent once, and a peer whose window is shut (a
  reader that fell behind) drops it and would wait for ever. So it goes
  only once the peer has taken what was already sent, for as long as it
  keeps taking it; a peer that takes nothing for `stall_ms` is closed
  plainly instead: ended, if not visibly broken, rather than left hanging.
  """
  def cut(socket, stall_ms \\ 5_000),
    do: cutting(socket, unsent(socket), stall_ms, stall_ms)

  @doc false
  # Goes round by the module's name, as every wait here does.
  def cutting(socket, 0, _left, _stall_ms) do
    :inet.setopts(socket, linger: {true, 0})
    :gen_tcp.close(socket)
  end

  def cutting(socket, unsent, left, stall_ms) when is_integer(unsent) and left > 0 do
    Process.sleep(20)

    case unsent(socket) do
      fewer when is_integer(fewer) and fewer < unsent ->
        __MODULE__.cutting(socket, fewer, stall_ms, stall_ms)

      same ->
        __MODULE__.cutting(socket, same, left - 20, stall_ms)
    end
  end

  def cutting(socket, _unsent, _left, _stall_ms), do: :gen_tcp.close(socket)

  # Bytes written to the socket and not yet acknowledged by its peer: the
  # port's queue and, on macOS, the kernel's (SO_NWRITE). Elsewhere only
  # the port's is known.
  defp unsent(socket) do
    with {:ok, [send_pend: queued]} <- :inet.getstat(socket, [:send_pend]) do
      case :inet.getopts(socket, [{:raw, 0xFFFF, 0x1024, 4}]) do
        {:ok, [{:raw, _, _, <<kernel::native-signed-32>>}]} -> queued + kernel
        _ -> queued
      end
    end
  end
end
