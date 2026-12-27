defmodule Loopyard.Terminals do
  @moduledoc """
  A shell on a machine, for an owner: its Terminal page
  (`LoopyardWeb.TerminalChannel`) and `loopyard shell` on this server's
  own Mac (`Loopyard.Terminals.Local`) both open one here, with `open/3`,
  and nothing else opens one.

  No SSH. The shell runs on the machine (`LoopyardRunner.Shell`), and its
  bytes ride the machine's own link as a Tether stream,
  `{:service, "shell", id, %{rows:, cols:}}`, inside the link's TLS (or
  the socket file on this machine), so nothing new listens and nothing
  is proven twice. The size changes by a cast on the same link,
  `{:resize, id, rows, cols}`. Nothing in either is a pty's own (no
  signals, no termios): bytes and a size, which a Windows machine could
  carry with ConPTY.

  ## The gate is here

  The runner cannot know who asked: it carries a shell for whoever the
  server opens one for. So this is the gate, asked at open and again
  whenever a person, a device or a machine changes (`gate/2`):

    * who: an owner, signed in on a device that is still theirs (never a
      member), or this Mac's command line (`:command_line`: someone who
      can open the server's own files, as `loopyard open` assumes);
    * the machine exists, and its Terminal switch is on (`Machine.terminal`,
      on unless an owner turned it off);
    * the machine offers a shell (its "services" fact,
      `LoopyardRunner.Abilities`): not one set up with `--no-shell`
      (which also refuses it itself, whatever is asked) nor one whose
      system has none. A runner from before it says nothing, which counts
      as allowing; its runner then refuses the stream as not understood,
      said as needing its update;
    * fewer than eight terminals are open on it.

  A terminal ends when its shell exits, when its viewer closes it, when
  the machine's link drops for more than a minute, at once when the gate closes (the switch
  turned off, the machine removed, the person signed out or no longer an
  owner), and 30 s after its viewer went away without coming back
  (`attach/3`, a socket that reconnects). There is no idle timeout: a
  person leaves a terminal open. This server restarting does not end
  the shell: the machine's keeper holds it, and the page that comes back
  takes it up again (`take_up/5`).

  ## What is written down

  Each open, refusal and end goes to the server's log: the terminal, the
  machine, who, and for an end how long and why. Never a byte of what was
  typed or shown.

  ## Flow

  What the shell writes reaches the viewer as `{:terminal, id, {:out,
  bytes}}`; it says what it has shown with `taken/2`, and no more than 1 MB
  is out unshown, so a flood waits on the machine, not in memory here.
  The end is `{:terminal, id, {:exited, status}}` or `{:terminal, id,
  {:ended, reason}}` (`words/2` says it).
  """
  use GenServer
  use Loopyard.StateVersion, version: 1, keys: []
  require Logger

  alias Loopyard.{Machine, Machines, People}
  alias Loopyard.Terminals.Session

  @max_per_machine 8

  @typedoc "Who a terminal is for."
  @type viewer :: {:person, person_id :: String.t(), device_id :: String.t()} | :command_line

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "The most terminals open on one machine at once."
  def max_per_machine, do: @max_per_machine

  @doc """
  Open a shell on machine `machine_id` for `viewer`, `size` its terminal
  (`%{rows:, cols:}`). The calling process is its viewer. `{:ok, id}`
  once the machine has started it, or `{:error, reason}` (`words/2`).
  """
  def open(machine_id, viewer, %{rows: rows, cols: cols})
      when is_integer(rows) and is_integer(cols) do
    size = %{rows: clamp(rows), cols: clamp(cols)}

    with :ok <- gate(machine_id, viewer),
         {:ok, id, pid} <- GenServer.call(__MODULE__, {:open, machine_id, viewer, size, self()}) do
      ref = Process.monitor(pid)

      receive do
        {:terminal, ^id, :opened} ->
          Process.demonitor(ref, [:flush])
          {:ok, id}

        {:terminal, ^id, {:refused, reason}} ->
          Process.demonitor(ref, [:flush])
          {:error, reason}

        {:DOWN, ^ref, _, _, _} ->
          {:error, :failed}
      after
        20_000 ->
          Process.demonitor(ref, [:flush])
          close(id)
          {:error, :timeout}
      end
    else
      {:error, reason} = refused ->
        note_refused(machine_id, viewer, reason)
        refused
    end
  end

  def open(_machine_id, _viewer, _size), do: {:error, :failed}

  @doc """
  Take up terminal `id` on machine `machine_id` again after this server
  restarted: the machine's keeper still holds its shell, and it goes on
  from byte `from` of what it wrote (what the page had). The calling
  process is its viewer. The gate is asked as for a new one, except that
  the machine may not be linked yet: it is waited for, as after a
  dropped link. `:ok`, and then `{:terminal, id, ...}` as for any other
  (`{:ended, :not_kept}` when the machine no longer has it), or
  `{:error, reason}`.
  """
  def take_up(machine_id, id, viewer, %{rows: rows, cols: cols}, from)
      when is_binary(id) and byte_size(id) in 1..64 and is_integer(rows) and is_integer(cols) and
             is_integer(from) and from >= 0 do
    size = %{rows: clamp(rows), cols: clamp(cols)}

    with ok when ok in [:ok, {:error, :offline}] <- gate(machine_id, viewer),
         true <- lookup(id) == nil || {:error, :failed},
         {:ok, ^id, _pid} <-
           GenServer.call(__MODULE__, {:open, machine_id, viewer, size, self(), {id, from}}) do
      :ok
    else
      {:error, reason} = refused ->
        note_refused(machine_id, viewer, reason)
        refused
    end
  end

  def take_up(_machine_id, _id, _viewer, _size, _from), do: {:error, :failed}

  @doc """
  Whether `viewer` may have a terminal on `machine_id` now: `:ok`, or
  `{:error, reason}`. Everything but the count (`open/3` holds that).
  """
  def gate(machine_id, viewer) do
    with :ok <- who(viewer),
         %Machine{} = machine <- Machines.get(machine_id) || {:error, :unknown_machine},
         true <- machine.terminal != false || {:error, :off},
         :ok <- offered(machine_id) do
      :ok
    end
  end

  @doc """
  Whether `viewer` is someone a machine's shell or screen is for: `:ok`
  for an owner on a device still theirs, or this Mac's command line;
  otherwise `{:error, :not_owner | :signed_out}`. `Loopyard.Screens` asks
  the same.
  """
  def who(:command_line), do: :ok

  def who({:person, person_id, device_id}) when is_binary(person_id) and is_binary(device_id) do
    with %{person_id: ^person_id} <- People.device(device_id) || {:error, :signed_out},
         person when not is_nil(person) <- People.get(person_id) || {:error, :signed_out},
         true <- People.owner?(person) || {:error, :not_owner} do
      :ok
    else
      {:error, _} = no -> no
      _ -> {:error, :signed_out}
    end
  end

  def who(_), do: {:error, :not_owner}

  # What the machine says of its shell, while it is linked: a machine
  # that says nothing (from before services were said) counts as
  # allowing; one not linked is offline.
  defp offered(machine_id) do
    if Machines.attached?(machine_id) do
      case service(machine_id) do
        "refused" -> {:error, :refused_here}
        "unsupported" -> {:error, :unsupported}
        _ -> :ok
      end
    else
      {:error, :offline}
    end
  end

  @doc """
  What machine `id` says of its shell: `"available"`, `"refused"`,
  `"unsupported"`, or nil when it is not linked. A runner from before
  services were said is `"available"`: it is counted as allowing.
  """
  def service(machine_id) do
    if Machines.attached?(machine_id) do
      case Machines.facts(machine_id)["services"] do
        %{"shell" => said} when said in ["available", "refused", "unsupported"] -> said
        _ -> "available"
      end
    end
  end

  @doc "Type `bytes` into terminal `id`: only its viewer may."
  def input(id, bytes) when is_binary(bytes), do: cast(id, {:in, self(), bytes})

  @doc "Terminal `id` is now `rows` by `cols`."
  def resize(id, rows, cols) when is_integer(rows) and is_integer(cols),
    do: cast(id, {:resize, self(), clamp(rows), clamp(cols)})

  @doc "The viewer has shown `n` more bytes of terminal `id`."
  def taken(id, n) when is_integer(n) and n > 0, do: cast(id, {:taken, self(), n})

  @doc "End terminal `id` (its viewer closed it)."
  def close(id), do: cast(id, {:close, self()})

  @doc """
  Take terminal `id` back as its viewer after a socket reconnected:
  only for the same viewer, and only within 30 s of the last one going.
  """
  def attach(id, viewer) do
    case lookup(id) do
      nil -> {:error, :gone}
      pid -> GenServer.call(pid, {:attach, viewer, self()})
    end
  catch
    :exit, _ -> {:error, :gone}
  end

  @doc "The terminals open now: id, machine, viewer and since when."
  def list do
    for {_id, pid} <-
          Registry.select(Loopyard.Terminals.Registry, [
            {{:"$1", :"$2", :_}, [], [{{:"$1", :"$2"}}]}
          ]),
        row = Session.row(pid),
        do: row
  end

  @doc "How many terminals are open on machine `machine_id`."
  def count(machine_id), do: Enum.count(list(), &(&1.machine == machine_id))

  defp lookup(id) when is_binary(id) do
    case Registry.lookup(Loopyard.Terminals.Registry, id) do
      [{pid, _}] -> pid
      [] -> nil
    end
  end

  defp lookup(_), do: nil

  defp cast(id, message) do
    case lookup(id) do
      nil -> :gone
      pid -> GenServer.cast(pid, message)
    end
  end

  defp clamp(n), do: n |> max(1) |> min(1000)

  @doc "Who a viewer is, in the log's words."
  def who_words(:command_line), do: "this Mac's command line"

  def who_words({:person, person_id, device_id}) do
    name =
      case People.get(person_id) do
        %{name: name} -> name
        _ -> "someone"
      end

    "#{name} (person #{person_id}, device #{device_id})"
  end

  @doc false
  def machine_words(machine_id) do
    case Machines.get(machine_id) do
      %{name: name} -> "#{name} (#{machine_id})"
      _ -> machine_id
    end
  end

  defp note_refused(machine_id, viewer, reason) do
    Logger.info(
      "terminal refused on #{machine_words(machine_id)} for #{who_words(viewer)}: #{reason}"
    )
  end

  @doc """
  What a refusal or an end says to the person, for machine `name`.
  """
  def words(reason, name \\ "This machine")
  def words(:not_owner, _), do: "Only an owner opens a terminal."
  def words(:signed_out, _), do: "This device was signed out."
  def words(:unknown_machine, _), do: "There is no such machine."
  def words(:removed, name), do: "#{name} was removed."
  def words(:off, name), do: "Terminal is turned off for #{name}."

  def words(:refused_here, name),
    do:
      "#{name} was set up without a terminal. Running its command there again " <>
        "without --no-shell changes that."

  def words(:unsupported, name), do: "#{name}'s system has no terminal Loopyard can open yet."
  def words(:offline, name), do: "#{name} is not linked right now."

  def words(:busy, name),
    do: "#{name} has #{@max_per_machine} terminals open, the most it takes at once."

  def words(:needs_update, name), do: "#{name} needs its update before it can open a terminal."
  def words(:link, name), do: "The link to #{name} dropped."
  def words(:not_kept, name), do: "#{name} no longer has that shell."
  def words(:closed, _), do: "The terminal was closed."
  def words(:away, _), do: "The terminal ended: this page was away for more than 30 seconds."
  def words(:timeout, name), do: "#{name} did not answer in time."
  def words(_other, name), do: "Could not open a terminal on #{name}."

  # --- the count, held in one place so two opens cannot both take the last ---

  @impl true
  def init(nil), do: {:ok, %{}}

  @impl true
  def handle_call({:open, machine_id, viewer, size, viewer_pid}, from, state),
    do: handle_call({:open, machine_id, viewer, size, viewer_pid, nil}, from, state)

  def handle_call({:open, machine_id, viewer, size, viewer_pid, again}, _from, state) do
    if count(machine_id) >= @max_per_machine do
      {:reply, {:error, :busy}, state}
    else
      {id, from} =
        again || {Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false), nil}

      case DynamicSupervisor.start_child(
             Loopyard.Terminals.Supervisor,
             {Session,
              %{
                id: id,
                machine: machine_id,
                viewer: viewer,
                size: size,
                pid: viewer_pid,
                from: from
              }}
           ) do
        {:ok, pid} -> {:reply, {:ok, id, pid}, state}
        _ -> {:reply, {:error, :failed}, state}
      end
    end
  end
end
