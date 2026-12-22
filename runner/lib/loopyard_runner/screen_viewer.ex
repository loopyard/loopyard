defmodule LoopyardRunner.ScreenViewer do
  @moduledoc """
  Another machine's screen, shown here in this system's own viewer (on a
  Mac, Apple's Screen Sharing): the service `"screen-viewer"`, which the
  server opens on the machine the person is sitting at
  (`Loopyard.Screens.Forward`), and splices to the other machine's
  `"screen"` stream.

  A stream `{:service, "screen-viewer", id, %{}}` is decided here, and
  the decision is the whole wait:

    1. a listener on this machine's loopback only (127.0.0.1, a port the
       system picks), for one connection;
    2. the system's viewer is opened at `vnc://127.0.0.1:PORT`
       (`LoopyardRunner.Opener`, named in the profile);
    3. the first connection from loopback within a minute is taken, and
       the listener closed at once, so nothing else can connect after it.

  Then the stream is accepted and carried both ways with the connection
  (`LoopyardRunner.Forward`), raw: what passes is RFB, and the other
  machine's login happens inside it, in the viewer. Nobody connecting in
  time, or the viewer not opening, refuses the stream (`:expired`,
  `:not_opened`), so the server knows before it opens the other machine's
  screen. The server sends only the id: params naming anything are
  refused as not understood. At most four wait or are carried at once.

  Nothing in the clear leaves this machine: the viewer's bytes reach the
  server only inside this runner's link (its TLS, or the socket file on
  the server's own machine).
  """

  alias LoopyardRunner.Forward

  @max 4
  @wait_ms 60_000

  @doc "How long the listener waits for the viewer (a test may shorten it)."
  def wait_ms, do: Application.get_env(:loopyard_runner, :screen_viewer_wait_ms, @wait_ms)

  @doc """
  A stream the server opened for this machine's viewer, with `opener` the
  system's (`LoopyardRunner.Opener`): what Tether is to answer, once the
  viewer connected or could not.
  """
  def accept(opener, id, params)
      when params == %{} and is_binary(id) and byte_size(id) in 1..64 do
    cond do
      open() >= @max ->
        {:refuse, :busy}

      not match?({:ok, _}, Registry.register(LoopyardRunner.Registry, {"screen-viewer", id}, nil)) ->
        {:refuse, :busy}

      true ->
        case connect(opener) do
          {:ok, socket} ->
            {:accept, fn stream -> Forward.both(socket, stream) end}

          {:error, reason} ->
            Registry.unregister(LoopyardRunner.Registry, {"screen-viewer", id})
            {:refuse, reason}
        end
    end
  end

  def accept(_opener, _id, _params), do: {:refuse, :not_understood}

  @doc "How many wait or are carried here now."
  def open,
    do:
      Registry.select(LoopyardRunner.Registry, [{{{"screen-viewer", :_}, :_, :_}, [], [true]}])
      |> length()

  # The one connection the viewer makes, or why there is none. The
  # listener is closed whatever happens: after the first connection, on
  # the deadline, and with this process if the server stops waiting.
  defp connect(opener) do
    case :gen_tcp.listen(0, Forward.options() ++ [ip: {127, 0, 0, 1}, backlog: 1]) do
      {:ok, listener} ->
        try do
          {:ok, port} = :inet.port(listener)

          with :ok <- opened(opener, "vnc://127.0.0.1:#{port}"),
               {:ok, socket} <- first(listener) do
            {:ok, socket}
          end
        after
          :gen_tcp.close(listener)
        end

      {:error, _} ->
        {:error, :failed}
    end
  end

  defp opened(opener, url) do
    case opener.open(url) do
      :ok -> :ok
      _ -> {:error, :not_opened}
    end
  end

  defp first(listener) do
    case :gen_tcp.accept(listener, wait_ms()) do
      {:ok, socket} ->
        # Bound to loopback, so only this machine reaches it; asked
        # again rather than assumed.
        case :inet.peername(socket) do
          {:ok, {{127, _, _, _}, _}} ->
            {:ok, socket}

          _ ->
            :gen_tcp.close(socket)
            {:error, :refused}
        end

      {:error, :timeout} ->
        {:error, :expired}

      {:error, _} ->
        {:error, :failed}
    end
  end
end
