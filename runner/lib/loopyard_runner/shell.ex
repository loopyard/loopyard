defmodule LoopyardRunner.Shell do
  @moduledoc """
  A login shell on this machine for a person at the server, carried on a
  Tether stream the server opened: `{:service, "shell", id, %{rows:,
  cols:}}` (`LoopyardRunner.Abilities`). No SSH: the stream rides the
  machine's own link, inside its TLS, so nothing new listens or is
  proven.

  The ability is this module; a way of doing it implements the callbacks
  (`LoopyardRunner.Shell.Pty`): whether it can here, a new shell of a
  size, and one it already holds, by id. A shell is held by a keeper
  (`LoopyardRunner.Keeper`), so it outlives the runner. Carrying it is the
  same whatever the way:

    * the stream's bytes are typed into the shell; the shell's bytes go
      back on the stream, read as fast as the server takes them (the
      keeper holds at most 256 KiB not yet passed on), so `cat` of a
      large file waits for a slow phone rather than piling up;
    * `{:resize, id, rows, cols}`, a cast on the link, is the terminal's
      new size;
    * the shell exiting ends the stream with `{:exited, status}` once
      everything it wrote is read;
    * the server closing the stream (the person left, Close, the gate)
      hangs the shell up, and everything it started goes with it (the
      keeper ends its whole session);
    * the link dropping, or the runner stopping (a switch, a restart),
      only lets go of the shell: the keeper holds it, and the server opens
      the same shell again once the machine is back (`%{from: n}` beside
      the size: the bytes it has had), within two minutes
      (`@kept_ms`), or the runner ends it.

  The runner does not know who asked: the server is the gate (an owner,
  the machine's switch on). The runner's own say is whether it offers a
  shell at all (`--no-shell`). At most 16 are open at once here, those
  waiting to be opened again included.
  """

  require Logger

  alias LoopyardRunner.Keeper
  alias Tether.Stream

  @callback available?() :: boolean()
  @callback open(id :: String.t(), rows :: pos_integer(), cols :: pos_integer()) ::
              {:ok, conn :: port()} | :error
  @callback resume(id :: String.t()) :: {:ok, conn :: port()} | :busy | :error

  @max 16
  # How long a shell let go of waits to be opened again before it is ended.
  @kept_ms 120_000

  defp kept_ms, do: Application.get_env(:loopyard_runner, :shell_kept_ms, @kept_ms)

  @doc """
  A stream for a shell, in the process that is to carry it: what Tether
  is to answer. The shell is started before it is accepted, so a machine
  that cannot start one refuses rather than accepting and ending. With
  `from:`, the shell `id` already open, taken up from that byte.
  """
  def accept(way, id, %{rows: rows, cols: cols} = params)
      when map_size(params) in [2, 3] and is_binary(id) and byte_size(id) in 1..64 and
             is_integer(rows) and rows in 1..1000 and is_integer(cols) and cols in 1..1000 do
    from = Map.get(params, :from)

    cond do
      map_size(params) == 3 and not (is_integer(from) and from >= 0) ->
        {:refuse, :not_understood}

      from == nil and open() >= @max ->
        {:refuse, :busy}

      not match?({:ok, _}, Registry.register(LoopyardRunner.Registry, {:shell, id}, nil)) ->
        {:refuse, :busy}

      true ->
        held =
          if from do
            claim(id)
            way.resume(id)
          else
            way.open(id, rows, cols)
          end

        case held do
          {:ok, conn} ->
            if from, do: Keeper.size(conn, rows, cols)
            {:accept, fn stream -> carry(conn, stream, id, from || 0) end}

          :busy ->
            Registry.unregister(LoopyardRunner.Registry, {:shell, id})
            {:refuse, :busy}

          :error ->
            Registry.unregister(LoopyardRunner.Registry, {:shell, id})
            {:refuse, if(from, do: :ended, else: :unsupported)}
        end
    end
  end

  def accept(_way, _id, _params), do: {:refuse, :not_understood}

  @doc "How many shells are open here, or kept waiting to be opened again."
  def open,
    do:
      Registry.select(LoopyardRunner.Registry, [
        {{{:"$1", :_}, :_, :_}, [{:orelse, {:==, :"$1", :shell}, {:==, :"$1", :shell_kept}}],
         [true]}
      ])
      |> length()

  @doc """
  End every shell here, carried or kept waiting, with everything each
  started: the machine was removed.
  """
  def end_all do
    LoopyardRunner.Registry
    |> Registry.select([
      {{{:"$1", :_}, :"$2", :_}, [{:orelse, {:==, :"$1", :shell}, {:==, :"$1", :shell_kept}}],
       [:"$2"]}
    ])
    |> Enum.each(&send(&1, :end))
  end

  @doc "The terminal of shell `id` is now `rows` by `cols`."
  def resize(id, rows, cols) when is_integer(rows) and is_integer(cols) do
    case Registry.lookup(LoopyardRunner.Registry, {:shell, id}) do
      [{pid, _}] -> send(pid, {:resize, rows, cols})
      [] -> :ok
    end

    :ok
  end

  @doc """
  Every shell a keeper holds here that no stream carries, as the runner
  starts: each waits `@kept_ms` to be opened again, then ends.
  """
  def adopt(opts \\ []) do
    state_dir = Keyword.get(opts, :state_dir, LoopyardRunner.state_dir())
    kept_ms = Keyword.get(opts, :kept_ms, kept_ms())

    with keeper when keeper != nil <- Keyword.get(opts, :keeper, LoopyardRunner.Systems.keeper()),
         {:ok, dir} <- keeper.dir(state_dir) do
      Enum.flat_map(keeper.list(dir), fn socket ->
        # One a process's keeper holds is the process's (`Procs.adopt/1`):
        # it answers taken, and is left alone.
        case keeper.attach(socket, 2_000) do
          {:ok, conn, %{mode: :shell, label: %{"kind" => "shell", "id" => id}}}
          when is_binary(id) ->
            :gen_tcp.close(conn)
            wait(id, kept_ms)
            [id]

          {:ok, conn, _other} ->
            :gen_tcp.close(conn)
            []

          _ ->
            []
        end
      end)
    else
      _ -> []
    end
  end

  # Let go of: kept for the server to open again, then ended.
  defp wait(id, kept_ms),
    do: Task.Supervisor.start_child(LoopyardRunner.Kept, fn -> kept(id, kept_ms) end)

  defp kept(id, kept_ms) do
    case Registry.register(LoopyardRunner.Registry, {:shell_kept, id}, nil) do
      {:ok, _} ->
        receive do
          :claimed ->
            :ok

          :end ->
            quit(id)
        after
          kept_ms ->
            Logger.info("runner: shell #{id} was not opened again; ending it")
            quit(id)
        end

      _ ->
        :ok
    end
  end

  defp quit(id) do
    with keeper when keeper != nil <- LoopyardRunner.Systems.keeper(),
         {:ok, dir} <- keeper.dir(LoopyardRunner.state_dir()),
         {:ok, conn, _} <- keeper.attach(keeper.socket(dir, key(id))) do
      keeper.quit(conn)
      _ = :gen_tcp.recv(conn, 0, 5_000)
      :gen_tcp.close(conn)
    end
  end

  # The wait for shell `id` is over: it is being opened again.
  defp claim(id) do
    case Registry.lookup(LoopyardRunner.Registry, {:shell_kept, id}) do
      [{pid, _}] ->
        ref = Process.monitor(pid)
        send(pid, :claimed)

        receive do
          {:DOWN, ^ref, _, _, _} -> :ok
        after
          2_000 -> :ok
        end

      [] ->
        :ok
    end
  end

  @doc false
  def key(id), do: "shell:" <> id

  defp carry(conn, stream, id, from) do
    owner = self()
    # Shown on the machine's Wire as a terminal, with its bytes and waits.
    LoopyardRunner.WireMeter.track(stream, {:shell})
    :ok = Keeper.from(conn, from)
    Keeper.active(conn)
    {reader, watch} = spawn_monitor(fn -> typed(stream, conn, owner) end)
    kept = keep_after(id, owner)
    loop(%{conn: conn, stream: stream, reader: reader, watch: watch, id: id, kept: kept})
  end

  # Whatever ends this carrier without ending the shell (the link
  # dropped; the link's process went, taking its streams' with it) leaves
  # the shell to its keeper, to be opened again for a while.
  defp keep_after(id, carrier) do
    {:ok, pid} =
      Task.Supervisor.start_child(LoopyardRunner.Kept, fn ->
        ref = Process.monitor(carrier)

        receive do
          :done -> :ok
          {:DOWN, ^ref, _, _, _} -> kept(id, kept_ms())
        end
      end)

    pid
  end

  # What the person types, into the shell, until the stream ends.
  defp typed(stream, conn, owner) do
    case Stream.recv(stream, :infinity) do
      {:ok, bytes} ->
        LoopyardRunner.WireMeter.counted(stream, :in, byte_size(bytes))

        if Keeper.data(conn, bytes) == :ok,
          do: typed(stream, conn, owner),
          else: send(owner, {:ended, :closed})

      {:error, :disconnected} ->
        send(owner, {:ended, :disconnected})

      _ended ->
        send(owner, {:ended, :closed})
    end
  end

  defp loop(s) do
    receive do
      {:tcp, conn, frame} when conn == s.conn ->
        case Keeper.decode(frame) do
          {:output, at, bytes} ->
            LoopyardRunner.WireMeter.sending(s.stream, true)
            sent = Stream.send(s.stream, bytes, :infinity)
            LoopyardRunner.WireMeter.sending(s.stream, false)

            case sent do
              :ok ->
                LoopyardRunner.WireMeter.counted(s.stream, :out, byte_size(bytes))
                Keeper.release(s.conn, at + byte_size(bytes), "")
                loop(s)

              {:error, :disconnected} ->
                let_go(s)

              {:error, _ended} ->
                hang_up(s)
            end

          {:ended, status} ->
            send(s.kept, :done)
            Process.exit(s.reader, :kill)
            Keeper.collected(s.conn)
            Stream.reset(s.stream, {:exited, status})

          _ ->
            loop(s)
        end

      {:tcp_closed, conn} when conn == s.conn ->
        send(s.kept, :done)
        Process.exit(s.reader, :kill)
        Stream.reset(s.stream, {:exited, nil})

      {:resize, rows, cols} ->
        Keeper.size(s.conn, rows, cols)
        loop(s)

      :end ->
        hang_up(s)

      {:ended, :disconnected} ->
        let_go(s)

      {:ended, _} ->
        hang_up(s)

      {:DOWN, ref, _, _, _} when ref == s.watch ->
        hang_up(s)

      {:tether_stream, _stream, {:closed, :disconnected}} ->
        let_go(s)

      {:tether_stream, _stream, {:closed, _why}} ->
        hang_up(s)

      _other ->
        loop(s)
    end
  end

  # The link dropped: the keeper keeps the shell for the server to open
  # again.
  defp let_go(s) do
    Process.exit(s.reader, :kill)
    :gen_tcp.close(s.conn)
    Registry.unregister(LoopyardRunner.Registry, {:shell, s.id})
    # This carrier ends now, and `keep_after/2` takes it from there.
    :ok
  end

  # The server closed it: the keeper hangs up the shell's whole session.
  defp hang_up(s) do
    send(s.kept, :done)
    Process.exit(s.reader, :kill)
    Keeper.quit(s.conn)
    :gen_tcp.close(s.conn)
    Stream.reset(s.stream, :closed)
    :ok
  end
end

defmodule LoopyardRunner.Shell.Pty do
  @moduledoc """
  A login shell on a pseudo-terminal, held by `loopyard-keeper`
  (`LoopyardRunner.Keeper`): the shell this machine's user logs in with
  (`$SHELL`, else the user's entry in the system's accounts), in their
  home folder (`$HOME`), started as a login shell, with a login's
  environment rather than the runner's. The same on macOS and Linux.
  """
  @behaviour LoopyardRunner.Shell

  alias LoopyardRunner.Keeper

  @impl true
  def available?, do: Keeper.carried?()

  @impl true
  def open(id, rows, cols) do
    label = %{"kind" => "shell", "id" => id}

    with {:ok, dir} <- Keeper.dir(),
         {:ok, socket, _keeper, _child} <-
           Keeper.start_shell(dir, LoopyardRunner.Shell.key(id), label, rows, cols),
         {:ok, conn, _hello} <- Keeper.attach(socket) do
      {:ok, conn}
    else
      _ -> :error
    end
  end

  @impl true
  def resume(id), do: resume(id, 10)

  # The carrier that let go may not have closed its side yet: taken for
  # a moment is busy, not ended.
  defp resume(id, tries) do
    with {:ok, dir} <- Keeper.dir(),
         {:ok, conn, %{mode: :shell, label: %{"id" => ^id}}} <-
           Keeper.attach(Keeper.socket(dir, LoopyardRunner.Shell.key(id))) do
      {:ok, conn}
    else
      {:ok, conn, _} ->
        :gen_tcp.close(conn)
        :error

      {:error, :taken} when tries > 1 ->
        Process.sleep(100)
        resume(id, tries - 1)

      {:error, :taken} ->
        :busy

      _ ->
        :error
    end
  end
end
