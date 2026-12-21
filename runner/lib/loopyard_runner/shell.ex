defmodule LoopyardRunner.Shell do
  @moduledoc """
  A login shell on this machine for a person at the server, carried on a
  Tether stream the server opened: `{:service, "shell", id, %{rows:,
  cols:}}` (`LoopyardRunner.Abilities`). No SSH: the stream rides the
  machine's own link, inside its TLS, so nothing new listens or is
  proven.

  The ability is this module; a way of doing it implements the callbacks
  (`LoopyardRunner.Shell.Pty`): whether it can here, and a port that
  speaks `LoopyardRunner.Pty`'s frames for a shell of a size. Carrying it
  is the same whatever the way:

    * the stream's bytes are typed into the shell; the shell's bytes go
      back on the stream, read as fast as the server takes them (the
      helper holds at most 256 KB out until told they were passed on), so
      `cat` of a large file waits for a slow phone rather than piling up;
    * `{:resize, id, rows, cols}`, a cast on the link, is the terminal's
      new size;
    * the shell exiting ends the stream with `{:exited, status}` once
      everything it wrote is read; the stream ending any other way (the
      person left, the link dropped, the runner stops) hangs the shell up,
      and everything it started goes with it (the helper ends its whole
      session).

  The runner does not know who asked: the server is the gate (an owner,
  the machine's switch on). The runner's own say is whether it offers a
  shell at all (`--no-shell`). At most 16 are open at once here.
  """

  alias LoopyardRunner.Pty
  alias Tether.Stream

  @callback available?() :: boolean()
  @callback open(rows :: pos_integer(), cols :: pos_integer()) :: {:ok, port()} | :error

  @max 16

  @doc """
  A stream for a shell, in the process that is to carry it: what Tether
  is to answer. The shell is started before it is accepted, so a machine
  that cannot start one refuses rather than accepting and ending.
  """
  def accept(way, id, %{rows: rows, cols: cols} = params)
      when map_size(params) == 2 and is_binary(id) and byte_size(id) in 1..64 and
             is_integer(rows) and rows in 1..1000 and is_integer(cols) and cols in 1..1000 do
    cond do
      open() >= @max ->
        {:refuse, :busy}

      not match?({:ok, _}, Registry.register(LoopyardRunner.Registry, {:shell, id}, nil)) ->
        {:refuse, :busy}

      true ->
        case way.open(rows, cols) do
          {:ok, port} ->
            {:accept, fn stream -> carry(port, stream) end}

          :error ->
            Registry.unregister(LoopyardRunner.Registry, {:shell, id})
            {:refuse, :unsupported}
        end
    end
  end

  def accept(_way, _id, _params), do: {:refuse, :not_understood}

  @doc "How many shells are open here."
  def open,
    do:
      Registry.select(LoopyardRunner.Registry, [{{{:shell, :_}, :_, :_}, [], [true]}]) |> length()

  @doc "The terminal of shell `id` is now `rows` by `cols`."
  def resize(id, rows, cols) when is_integer(rows) and is_integer(cols) do
    case Registry.lookup(LoopyardRunner.Registry, {:shell, id}) do
      [{pid, _}] -> send(pid, {:resize, rows, cols})
      [] -> :ok
    end

    :ok
  end

  defp carry(port, stream) do
    owner = self()
    # Shown on the machine's Wire as a terminal, with its bytes and waits.
    LoopyardRunner.WireMeter.track(stream, {:shell})
    {reader, watch} = spawn_monitor(fn -> typed(stream, port, owner) end)
    loop(%{port: port, stream: stream, reader: reader, watch: watch})
  end

  # What the person types, into the shell, until the stream ends.
  defp typed(stream, port, owner) do
    case Stream.recv(stream, :infinity) do
      {:ok, bytes} ->
        LoopyardRunner.WireMeter.counted(stream, :in, byte_size(bytes))

        if Pty.data(port, bytes) == :ok,
          do: typed(stream, port, owner),
          else: send(owner, :hang_up)

      _ended ->
        send(owner, :hang_up)
    end
  end

  defp loop(s) do
    receive do
      {port, {:data, "d" <> bytes}} when port == s.port ->
        LoopyardRunner.WireMeter.sending(s.stream, true)
        sent = Stream.send(s.stream, bytes, :infinity)
        LoopyardRunner.WireMeter.sending(s.stream, false)

        case sent do
          :ok ->
            LoopyardRunner.WireMeter.counted(s.stream, :out, byte_size(bytes))
            Pty.taken(port, byte_size(bytes))
            loop(s)

          {:error, _ended} ->
            hang_up(s)
        end

      {port, {:exit_status, status}} when port == s.port ->
        Process.exit(s.reader, :kill)
        Stream.reset(s.stream, {:exited, status})

      {:resize, rows, cols} ->
        Pty.size(s.port, rows, cols)
        loop(s)

      :hang_up ->
        hang_up(s)

      {:DOWN, ref, _, _, _} when ref == s.watch ->
        hang_up(s)

      {:tether_stream, _stream, {:closed, _why}} ->
        hang_up(s)

      _other ->
        loop(s)
    end
  end

  # The helper reads the end of its input as the person gone: it hangs
  # up the shell's whole session and exits.
  defp hang_up(s) do
    Process.exit(s.reader, :kill)

    try do
      Port.close(s.port)
    rescue
      ArgumentError -> :ok
    end

    Stream.reset(s.stream, :closed)
    :ok
  end
end

defmodule LoopyardRunner.Shell.Pty do
  @moduledoc """
  A login shell on a pseudo-terminal, by `loopyard-pty` (`LoopyardRunner.Pty`):
  the shell this machine's user logs in with (`$SHELL`, else the user's
  entry in the system's accounts), in their home folder (`$HOME`), started
  as a login shell, with a login's environment rather than the runner's.
  The same on macOS and Linux.
  """
  @behaviour LoopyardRunner.Shell

  @impl true
  def available?, do: LoopyardRunner.Pty.carried?()

  @impl true
  def open(rows, cols) do
    LoopyardRunner.Pty.open(["shell", Integer.to_string(rows), Integer.to_string(cols)])
  end
end
