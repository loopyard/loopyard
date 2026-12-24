defmodule Loopyard.Terminals.Session do
  @moduledoc """
  One open terminal (`Loopyard.Terminals`): the stream to the machine's
  shell, and the one viewer it is shown to. It owns the stream; a reader
  takes what the shell writes and hands it here, held until the viewer
  has room; a writer types what the viewer sends, in order, so a shell
  that is not reading makes only the writer wait.

  The machine's keeper holds the shell through a dropped link or a
  runner switch (`LoopyardRunner.Shell`). So the link dropping does not
  end the terminal: it waits up to a minute (`@back_ms`) for the machine,
  then opens the same shell again from the bytes it has had (`from:`),
  so nothing is lost or shown twice. What is typed meanwhile waits here
  (at most `@typed_max` bytes; more is not taken).

  This server restarting ends this process and not the shell: the page
  that comes back asks for the same shell by its id and the bytes it had
  (`Terminals.take_up/5`), and a new one of these takes it up the same
  way, for as long as the machine keeps a shell let go of
  (`LoopyardRunner.Shell`, two minutes).
  """
  use GenServer, restart: :temporary

  use Loopyard.StateVersion,
    version: 1,
    keys: [
      :id,
      :machine,
      :viewer,
      :viewer_pid,
      :watch,
      :size,
      :stream,
      :peer,
      :reader,
      :writer,
      :unshown,
      :held,
      :away,
      :opened_at,
      :got,
      :dropped,
      :typed,
      :typed_size,
      :taken_up
    ]

  require Logger

  alias Loopyard.Deploy.Loop
  alias Loopyard.{Machines, People, Terminals}
  alias Tether.Stream

  # Bytes shown to the viewer and not yet said to be taken, at most.
  @window 1_048_576
  # How long a viewer may be gone before the terminal ends.
  @away_ms Application.compile_env(:loopyard, :terminal_away_ms, 30_000)
  # How long the machine has to start the shell.
  @open_ms 15_000
  # How long a dropped link has to come back before the terminal ends,
  # and how often it is tried meanwhile.
  @back_ms Application.compile_env(:loopyard, :terminal_back_ms, 60_000)
  @retry_ms 2_000
  # What may be typed while the link is down.
  @typed_max 65_536

  def start_link(args), do: GenServer.start_link(__MODULE__, args)

  @doc false
  def row(pid) do
    GenServer.call(pid, :row, 2_000)
  catch
    :exit, _ -> nil
  end

  @impl true
  def init(%{id: id, machine: machine} = args) do
    Process.flag(:trap_exit, true)

    case Registry.register(Loopyard.Terminals.Registry, id, machine) do
      {:ok, _} -> init(args, Map.get(args, :from))
      {:error, _} -> {:stop, :taken}
    end
  end

  defp init(%{id: id, machine: machine, viewer: viewer, size: size, pid: viewer_pid}, from) do
    state = %{
      id: id,
      machine: machine,
      viewer: viewer,
      viewer_pid: viewer_pid,
      watch: Process.monitor(viewer_pid),
      size: size,
      stream: nil,
      peer: nil,
      reader: nil,
      writer: nil,
      unshown: 0,
      held: nil,
      away: nil,
      opened_at: nil,
      # Bytes had from the shell, all streams together: where it is
      # taken up again.
      got: from || 0,
      # While the link is down: the deadline, and what was typed.
      dropped: nil,
      typed: [],
      typed_size: 0,
      # Asked for again after this server restarted, and not yet had.
      taken_up: false
    }

    {:ok, state, {:continue, if(from, do: :take_up, else: :open)}}
  end

  @impl true
  def handle_continue(:open, state) do
    Machines.subscribe()
    People.subscribe()

    with {:viewer, {:person, _, device}} <- {:viewer, state.viewer},
         do: Phoenix.PubSub.subscribe(Loopyard.PubSub, People.socket_id(device))

    case connect(state, state.size) do
      {:ok, peer, stream} ->
        send(state.viewer_pid, {:terminal, state.id, :opened})

        Logger.info(
          "terminal #{state.id} opened on #{Terminals.machine_words(state.machine)} " <>
            "by #{Terminals.who_words(state.viewer)}"
        )

        {:noreply, carry(%{state | opened_at: System.monotonic_time(:millisecond)}, peer, stream)}

      {:error, reason} ->
        Logger.info(
          "terminal refused on #{Terminals.machine_words(state.machine)} for " <>
            "#{Terminals.who_words(state.viewer)}: #{inspect(reason)}"
        )

        send(state.viewer_pid, {:terminal, state.id, {:refused, reason}})
        {:stop, :normal, state}
    end
  end

  # A shell this server opened before it restarted, which the machine's
  # keeper still holds: taken up from the byte its page had, as after a
  # dropped link, once the machine is linked again.
  def handle_continue(:take_up, state) do
    Machines.subscribe()
    People.subscribe()

    with {:viewer, {:person, _, device}} <- {:viewer, state.viewer},
         do: Phoenix.PubSub.subscribe(Loopyard.PubSub, People.socket_id(device))

    Logger.info(
      "terminal #{state.id} on #{Terminals.machine_words(state.machine)} asked for again by " <>
        "#{Terminals.who_words(state.viewer)}, from byte #{state.got}"
    )

    now = System.monotonic_time(:millisecond)
    reopen(%{state | opened_at: now, dropped: now + @back_ms, taken_up: true}, true)
  end

  defp carry(state, peer, stream) do
    session = self()
    reader = spawn_link(fn -> read(stream, session) end)

    writer =
      spawn_link(fn ->
        Loop.mark()
        write(stream, session)
      end)

    %{state | peer: peer, stream: stream, reader: reader, writer: writer}
  end

  # The machine's own link, and a shell on it: a new one, or with
  # `from:` the one it holds, taken up from that byte.
  defp connect(state, params) do
    open = {:service, "shell", state.id, params}

    with peer when is_pid(peer) <-
           Loopyard.RunnerLink.peer(Machines.runner(state.machine)) || {:error, :offline} do
      case Stream.open(peer, open, @open_ms) do
        {:ok, stream} -> {:ok, peer, stream}
        {:error, :unsupported} -> {:error, :needs_update}
        {:error, {:refused, :not_understood}} -> {:error, :needs_update}
        {:error, {:refused, :refused}} -> {:error, :refused_here}
        {:error, {:refused, :unsupported}} -> {:error, :unsupported}
        {:error, {:refused, :busy}} -> {:error, :busy}
        {:error, {:refused, :ended}} -> {:error, :ended}
        {:error, :busy} -> {:error, :busy}
        {:error, :timeout} -> {:error, :timeout}
        {:error, _} -> {:error, :failed}
      end
    end
  end

  @doc false
  # Goes round by the module's name, so it runs the code there is now
  # after a deploy (`Loopyard.Deploy.Loop`).
  def read(stream, session) do
    case Stream.recv(stream, Loop.wait_ms()) do
      {:error, :timeout} ->
        __MODULE__.read(stream, session)

      {:ok, bytes} ->
        handed(Loop.hand(session, {:out, bytes}), stream, session)

      {:error, {:reset, {:exited, status}}} when is_integer(status) ->
        GenServer.cast(session, {:exited, status})

      :eof ->
        GenServer.cast(session, {:exited, nil})

      {:error, :disconnected} ->
        GenServer.cast(session, {:dropped, self()})

      {:error, _} ->
        GenServer.cast(session, {:ended, :link})
    end
  end

  @doc false
  # Held until the viewer has room, or is back.
  def handed(request, stream, session) do
    case Loop.answer(request) do
      {:ok, :ok} -> __MODULE__.read(stream, session)
      :waiting -> __MODULE__.handed(request, stream, session)
      :gone -> :ok
    end
  end

  @doc false
  def write(stream, session) do
    receive do
      :new_code ->
        __MODULE__.write(stream, session)

      {:in, bytes} ->
        sent(Loop.ask(Stream, :send, [stream, bytes, :infinity]), stream, session)
    end
  end

  @doc false
  def sent(request, stream, session) do
    case Loop.answer(request) do
      :waiting ->
        __MODULE__.sent(request, stream, session)

      {:ok, :ok} ->
        write(stream, session)

      {:ok, {:error, :disconnected}} ->
        GenServer.cast(session, {:dropped, self()})
        let_go_of()

      {:ok, {:error, _}} ->
        :ok
    end
  end

  @doc false
  # Waits to be let go of, so its exit is not taken for the end.
  def let_go_of do
    receive do
      _ -> __MODULE__.let_go_of()
    end
  end

  @impl true
  def handle_call({:out, bytes}, {pid, _} = from, %{reader: pid} = state) do
    state = %{state | got: state.got + byte_size(bytes)}

    if state.away == nil and state.unshown < @window do
      send(state.viewer_pid, {:terminal, state.id, {:out, bytes}})
      {:reply, :ok, %{state | unshown: state.unshown + byte_size(bytes)}}
    else
      # Behind what a reader let go of was holding, if any.
      before = if state.held, do: elem(state.held, 1), else: ""
      {:noreply, %{state | held: {from, before <> bytes}}}
    end
  end

  # From a stream already let go of: had again from `got`.
  def handle_call({:out, _bytes}, _from, state), do: {:reply, :ok, state}

  def handle_call({:attach, viewer, pid}, _from, %{viewer: viewer} = state)
      when state.away != nil do
    Process.cancel_timer(state.away)

    state = %{
      state
      | viewer_pid: pid,
        watch: Process.monitor(pid),
        away: nil,
        unshown: 0
    }

    {:reply, {:ok, state.size}, release(state)}
  end

  def handle_call({:attach, _viewer, _pid}, _from, state), do: {:reply, {:error, :gone}, state}

  def handle_call(:row, _from, state) do
    {:reply,
     %{
       id: state.id,
       machine: state.machine,
       viewer: state.viewer,
       open: state.stream != nil and state.dropped == nil,
       away: state.away != nil
     }, state}
  end

  @impl true
  def handle_cast({:in, pid, bytes}, %{viewer_pid: pid, dropped: nil, writer: writer} = state)
      when is_pid(writer) do
    send(writer, {:in, bytes})
    {:noreply, state}
  end

  def handle_cast({:in, pid, bytes}, %{viewer_pid: pid} = state) when state.dropped != nil do
    if state.typed_size + byte_size(bytes) <= @typed_max,
      do:
        {:noreply,
         %{state | typed: [state.typed, bytes], typed_size: state.typed_size + byte_size(bytes)}},
      else: {:noreply, state}
  end

  def handle_cast(
        {:resize, pid, rows, cols},
        %{viewer_pid: pid, dropped: nil, peer: peer} = state
      )
      when is_pid(peer) do
    _ = Tether.cast(peer, {:resize, state.id, rows, cols})
    {:noreply, %{state | size: %{rows: rows, cols: cols}}}
  end

  # Said with the size when the shell is opened again.
  def handle_cast({:resize, pid, rows, cols}, %{viewer_pid: pid} = state)
      when state.dropped != nil,
      do: {:noreply, %{state | size: %{rows: rows, cols: cols}}}

  def handle_cast({:dropped, pid}, state) when pid in [state.reader, state.writer],
    do: {:noreply, drop(state)}

  def handle_cast({:dropped, _pid}, state), do: {:noreply, state}

  def handle_cast({:taken, pid, n}, %{viewer_pid: pid} = state),
    do: {:noreply, release(%{state | unshown: max(state.unshown - n, 0)})}

  def handle_cast({:close, pid}, %{viewer_pid: pid} = state), do: finish(state, :closed)

  def handle_cast({:exited, status}, state) do
    send(state.viewer_pid, {:terminal, state.id, {:exited, status}})
    finish(state, {:exited, status}, false)
  end

  def handle_cast({:ended, :link}, %{dropped: dropped} = state) when dropped != nil,
    do: {:noreply, state}

  def handle_cast({:ended, reason}, state), do: finish(state, reason)
  def handle_cast(_other, state), do: {:noreply, state}

  @impl true
  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{watch: ref} = state) do
    {:noreply, %{state | away: Process.send_after(self(), :away, @away_ms), watch: nil}}
  end

  def handle_info(:away, %{away: timer} = state) when timer != nil, do: finish(state, :away)

  # The gate, asked again whenever a person, a device or a machine changes.
  def handle_info({:machines, _}, %{dropped: nil} = state), do: recheck(state)
  def handle_info({:machines, _}, state), do: reopen(state, false)

  def handle_info(:retry, %{dropped: dropped} = state) when dropped != nil,
    do: reopen(state, true)

  def handle_info({:people, _}, state), do: recheck(state)

  def handle_info(%Phoenix.Socket.Broadcast{event: "disconnect"}, state),
    do: finish(state, :signed_out)

  def handle_info({:EXIT, pid, _reason}, state)
      when is_pid(pid) and pid in [state.reader, state.writer],
      do: finish(state, :link)

  def handle_info(_other, state), do: {:noreply, state}

  defp recheck(state) do
    case Terminals.gate(state.machine, state.viewer) do
      :ok -> {:noreply, state}
      # The keeper holds the shell; the link may well be back.
      {:error, :offline} -> {:noreply, drop(state)}
      {:error, :unknown_machine} -> finish(state, :removed)
      {:error, reason} -> finish(state, reason)
    end
  end

  # The link dropped (a switch, a restart, the network): this stream is
  # over, the shell is not. Its reader and writer are let go of quietly.
  defp drop(%{dropped: nil} = state) do
    for pid <- [state.reader, state.writer], is_pid(pid) do
      Process.unlink(pid)
      Process.exit(pid, :kill)
    end

    Logger.info(
      "terminal #{state.id}: the link to #{Terminals.machine_words(state.machine)} dropped; " <>
        "waiting for it"
    )

    Process.send_after(self(), :retry, @retry_ms)

    %{
      state
      | held: state.held && {nil, elem(state.held, 1)},
        reader: nil,
        writer: nil,
        stream: nil,
        peer: nil,
        dropped: System.monotonic_time(:millisecond) + @back_ms
    }
  end

  defp drop(state), do: state

  # The same shell again, from the bytes had; tried whenever a machine
  # changes and every `@retry_ms`, until `@back_ms` is over.
  defp reopen(state, timer?) do
    case Terminals.gate(state.machine, state.viewer) do
      ok_or_offline when ok_or_offline in [:ok, {:error, :offline}] ->
        size = %{rows: state.size.rows, cols: state.size.cols, from: state.got}

        case ok_or_offline == :ok && connect(state, size) do
          {:ok, peer, stream} ->
            Logger.info(
              "terminal #{state.id} taken up again on " <>
                "#{Terminals.machine_words(state.machine)} from byte #{state.got}"
            )

            state = carry(%{state | dropped: nil, taken_up: false}, peer, stream)

            if state.typed_size > 0,
              do: send(state.writer, {:in, IO.iodata_to_binary(state.typed)})

            {:noreply, %{state | typed: [], typed_size: 0}}

          {:error, why} when why in [:ended, :needs_update] ->
            finish(state, if(state.taken_up, do: :not_kept, else: :link))

          _not_yet ->
            cond do
              System.monotonic_time(:millisecond) >= state.dropped ->
                finish(state, if(state.taken_up, do: :not_kept, else: :link))

              timer? ->
                Process.send_after(self(), :retry, @retry_ms)
                {:noreply, state}

              true ->
                {:noreply, state}
            end
        end

      {:error, :unknown_machine} ->
        finish(state, :removed)

      {:error, reason} ->
        finish(state, reason)
    end
  end

  # The output held for a viewer with no room, given once there is.
  defp release(%{held: {from, bytes}} = state)
       when state.away == nil and state.unshown < @window do
    send(state.viewer_pid, {:terminal, state.id, {:out, bytes}})
    if from, do: GenServer.reply(from, :ok)
    %{state | held: nil, unshown: state.unshown + byte_size(bytes)}
  end

  defp release(state), do: state

  defp finish(state, reason, tell? \\ true) do
    if tell? and state.away == nil,
      do: send(state.viewer_pid, {:terminal, state.id, {:ended, reason}})

    {:stop, {:shutdown, reason}, state}
  end

  @impl true
  def terminate(reason, state) do
    # This server stopping is not the person closing it: the stream goes
    # with the link, and the machine's keeper holds the shell for the
    # page to ask for again (`Terminals.take_up/5`).
    if state.stream && reason != :shutdown, do: Stream.reset(state.stream, :closed)

    if state.opened_at do
      why =
        case reason do
          {:shutdown, {:exited, status}} -> "the shell exited (#{inspect(status)})"
          {:shutdown, why} -> to_string(why)
          other -> inspect(other)
        end

      seconds = div(System.monotonic_time(:millisecond) - state.opened_at, 1000)

      Logger.info(
        "terminal #{state.id} on #{Terminals.machine_words(state.machine)} for " <>
          "#{Terminals.who_words(state.viewer)} ended after #{seconds}s: #{why}"
      )
    end

    :ok
  end
end
