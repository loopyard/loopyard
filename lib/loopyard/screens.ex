defmodule Loopyard.Screens do
  @moduledoc """
  A machine's screen, for an owner: every front end opens one here, with
  `open/2`, and nothing else opens one. The usual one is the system's own
  viewer (Apple's Screen Sharing) on the machine the person is at
  (`Loopyard.Screens.Forward`, that machine told by `at/2`); the fallback
  is the screen socket (`LoopyardWeb.ScreenSocket`), which the Screen
  page's viewer (`LoopyardWeb.ScreenLive`, noVNC) speaks.

  The machine's side is its own screen sharing service, reached by its
  runner on its own loopback as a named machine port
  (`LoopyardRunner.MachinePort`, the same dial and pump as an agent's port;
  on a Mac, Screen Sharing at 5900), and the stream is opened as a
  forwarded port's is (`Loopyard.Ports.stream/2`). Its bytes ride the machine's link as a Tether stream,
  `{:service, "screen", id, %{}}`, raw both ways: the RFB protocol, which
  nothing here reads. Nothing here is a Mac's: which program speaks RFB on
  a machine is that machine's way. The system's own login still applies
  inside the protocol, and Loopyard never sees or handles those
  credentials.

  ## The gate is here, as for a terminal

  Asked at open and again whenever a person, a device or a machine changes
  (`gate/2`):

    * who: an owner, signed in on a device that is still theirs
      (`Loopyard.Terminals.who/1`, the same rule as a terminal's);
    * the machine exists, and its Screen switch is on (`Machine.screen`,
      on unless an owner turned it off);
    * the machine offers its screen (its "services" fact): not one set up
      with `--no-screen` (which refuses it itself too), nor one whose
      system has no way. One whose Screen Sharing is `"off"` is still
      asked: it looks again as it opens, so turning it on at that Mac works
      at once, and it refuses `:off` if it still is;
    * fewer than four are open on it.

  A screen ends when its viewer goes (no grace: a viewer's connection is
  the screen sharing session itself, which cannot be taken back halfway),
  when the machine's side closes it, when the link drops, and at once when
  the gate closes.

  ## What is written down

  Each open, refusal and end goes to the server's log: the screen, the
  machine, who, and for an end how long and why. Never a byte of what
  passed.

  ## Flow

  What the machine sends reaches the viewer as `{:screen, id, {:data,
  bytes}}`; it says what it has passed on with `taken/2`, and no more than
  1 MB is out unpassed, so a flood waits on the machine, not in memory
  here. What the viewer sends goes with `input/2`. The end is `{:screen,
  id, {:ended, reason}}` (`words/2` says it).
  """
  use GenServer
  use Loopyard.StateVersion, version: 1, keys: []
  require Logger

  alias Loopyard.{Machine, Machines, Terminals}
  alias Loopyard.Screens.Session

  @max_per_machine 4

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "The most screens open on one machine at once."
  def max_per_machine, do: @max_per_machine

  @doc """
  Open machine `machine_id`'s screen for `viewer`
  (`t:Loopyard.Terminals.viewer/0`). The calling process is its viewer.
  `{:ok, id}` once the machine's service took the connection, or
  `{:error, reason}` (`words/2`).
  """
  def open(machine_id, viewer) do
    with :ok <- gate(machine_id, viewer),
         {:ok, id, pid} <- GenServer.call(__MODULE__, {:open, machine_id, viewer, self()}) do
      ref = Process.monitor(pid)

      receive do
        {:screen, ^id, :opened} ->
          Process.demonitor(ref, [:flush])
          {:ok, id}

        {:screen, ^id, {:refused, reason}} ->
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

  @doc """
  Whether `viewer` may have machine `machine_id`'s screen now: `:ok`, or
  `{:error, reason}`. Everything but the count (`open/2` holds that).
  """
  def gate(machine_id, viewer) do
    with :ok <- Terminals.who(viewer),
         %Machine{} = machine <- Machines.get(machine_id) || {:error, :unknown_machine},
         true <- machine.screen != false || {:error, :off},
         :ok <- offered(machine_id) do
      :ok
    end
  end

  defp offered(machine_id) do
    case service(machine_id) do
      nil -> {:error, :offline}
      "refused" -> {:error, :refused_here}
      "unsupported" -> {:error, :unsupported}
      _available_or_off -> :ok
    end
  end

  @doc """
  What machine `id` says of its screen: `"available"`, `"off"` (Screen
  Sharing is off there), `"refused"`, `"unsupported"`, or nil when it is
  not linked. A runner from before services were said is `"available"`:
  it is counted as allowing, and refuses the stream as needing its update.
  """
  def service(machine_id) do
    if Machines.attached?(machine_id) do
      case Machines.facts(machine_id)["services"] do
        %{"screen" => said} when said in ["available", "off", "refused", "unsupported"] -> said
        _ -> "available"
      end
    end
  end

  @doc """
  Whether machine `at` can show another machine's screen in its own
  viewer now (`LoopyardRunner.ScreenViewer`, `Loopyard.Screens.Forward`):
  `:ok`, or `{:error, reason}`. A runner from before it says nothing,
  which is no.
  """
  def viewer(at) do
    cond do
      not is_binary(at) or Machines.get(at) == nil -> {:error, :viewer_unknown}
      not Machines.attached?(at) -> {:error, :viewer_offline}
      viewer_service(at) == "available" -> :ok
      true -> {:error, :viewer_unsupported}
    end
  end

  defp viewer_service(at), do: (Machines.facts(at)["services"] || %{})["screen-viewer"]

  @doc """
  Which machine a person is at, for showing a screen there: told from
  their page's request, never from a setting. `seen` is
  `%{here: bool, relayed: bool, peer: ip | nil, kind: "phone" | "tablet"
  | "computer"}` (`LoopyardWeb.MachinesLive` reads it at mount).

    * `{:at, id}`: one machine that can show it. The server's own
      ("local") for a request from this computer (a loopback, or one of
      this computer's own addresses); otherwise the one machine whose link
      comes from the request's address ("seen_at", as this side saw its
      connection).
    * `{:choose, ids}`: it cannot be told, through the relay or where
      several machines share the address: the person picks.
    * `:none`: a phone or a tablet, an address no machine links from, or
      no machine that can show one. The in-page viewer is the way then.
  """
  def at(seen, machines \\ Machines.list()) do
    viewers =
      for %{attached: true, machine: machine, facts: facts} <- machines,
          (facts["services"] || %{})["screen-viewer"] == "available",
          do: {machine, facts}

    peer = seen[:peer] && to_string(:inet.ntoa(plain_ip(seen[:peer])))

    cond do
      seen[:kind] in ["phone", "tablet"] or viewers == [] ->
        :none

      seen[:relayed] ->
        {:choose, viewers |> Enum.sort_by(fn {m, _} -> {!m.local, m.name} end) |> ids()}

      seen[:here] or (seen[:peer] && own_address?(plain_ip(seen[:peer]))) ->
        case Enum.find(viewers, fn {m, _} -> m.local end) do
          {m, _} -> {:at, m.id}
          nil -> :none
        end

      peer ->
        case Enum.filter(viewers, fn {_, f} -> f["seen_at"] == peer end) do
          [{m, _}] -> {:at, m.id}
          [] -> :none
          several -> {:choose, several |> Enum.sort_by(fn {m, _} -> m.name end) |> ids()}
        end

      true ->
        :none
    end
  end

  defp ids(viewers), do: Enum.map(viewers, fn {m, _} -> m.id end)

  # An IPv4 address seen through an IPv6 socket is the IPv4 one.
  defp plain_ip({0, 0, 0, 0, 0, 0xFFFF, a, b}),
    do: {Bitwise.bsr(a, 8), Bitwise.band(a, 255), Bitwise.bsr(b, 8), Bitwise.band(b, 255)}

  defp plain_ip(ip), do: ip

  defp own_address?(ip) do
    case :inet.getifaddrs() do
      {:ok, ifs} -> Enum.any?(ifs, fn {_, opts} -> {:addr, ip} in opts end)
      _ -> false
    end
  end

  @doc "Bytes the viewer sends to screen `id`: only its viewer may."
  def input(id, bytes) when is_binary(bytes), do: cast(id, {:in, self(), bytes})

  @doc "The viewer has passed on `n` more bytes of screen `id`."
  def taken(id, n) when is_integer(n) and n > 0, do: cast(id, {:taken, self(), n})

  @doc "End screen `id` (its viewer closed it)."
  def close(id), do: cast(id, {:close, self()})

  @doc "The screens open now: id, machine, viewer."
  def list do
    for {_id, pid} <-
          Registry.select(Loopyard.Screens.Registry, [
            {{:"$1", :"$2", :_}, [], [{{:"$1", :"$2"}}]}
          ]),
        row = Session.row(pid),
        do: row
  end

  @doc "How many screens are open on machine `machine_id`."
  def count(machine_id), do: Enum.count(list(), &(&1.machine == machine_id))

  defp cast(id, message) when is_binary(id) do
    case Registry.lookup(Loopyard.Screens.Registry, id) do
      [{pid, _}] -> GenServer.cast(pid, message)
      [] -> :gone
    end
  end

  defp cast(_id, _message), do: :gone

  defp note_refused(machine_id, viewer, reason) do
    Logger.info(
      "screen refused on #{Terminals.machine_words(machine_id)} for " <>
        "#{Terminals.who_words(viewer)}: #{reason}"
    )
  end

  @doc "What a refusal or an end says to the person, for machine `name`."
  def words(reason, name \\ "This machine")
  def words(:not_owner, _), do: "Only an owner opens a machine's screen."
  def words(:signed_out, _), do: "This device was signed out."
  def words(:unknown_machine, _), do: "There is no such machine."
  def words(:removed, name), do: "#{name} was removed."
  def words(:off, name), do: "Screen sharing is turned off for #{name} in Loopyard."

  def words(:screen_off, name),
    do:
      "Screen Sharing is off on #{name}. Someone at that Mac turns it on, as an " <>
        "administrator, in System Settings, General, Sharing."

  def words(:refused_here, name),
    do:
      "#{name} was set up without screen sharing. Running its command there again " <>
        "without --no-screen changes that."

  def words(:unsupported, name),
    do: "#{name}'s system has no screen sharing Loopyard can open yet."

  def words(:offline, name), do: "#{name} is not linked right now."

  def words(:busy, name),
    do: "#{name} has #{@max_per_machine} screens open, the most it takes at once."

  def words(:needs_update, name), do: "#{name} needs its update before it can share its screen."
  def words(:link, name), do: "The link to #{name} dropped."
  def words(:ended_there, name), do: "Screen Sharing on #{name} ended the connection."
  def words(:closed, _), do: "The screen was closed."
  def words(:timeout, name), do: "#{name} did not answer in time."
  # The person's own machine, which shows the screen (`Screens.Forward`):
  # `name` is that machine's.
  def words(:viewer_unknown, _), do: "There is no such machine to open it on."
  def words(:viewer_offline, name), do: "#{name} is not linked right now."
  def words(:viewer_unsupported, name), do: "#{name} cannot open Screen Sharing."

  def words(:viewer_needs_update, name),
    do: "#{name} needs its update before it can open Screen Sharing."

  def words(:viewer_not_opened, name), do: "Screen Sharing did not open on #{name}."

  def words(:viewer_expired, name),
    do: "Screen Sharing on #{name} did not connect within a minute."

  def words(:viewer_busy, name), do: "#{name} is opening as many screens as it takes at once."
  def words(:closed_there, name), do: "Screen Sharing on #{name} was closed."
  def words(_other, name), do: "Could not open #{name}'s screen."

  @doc "Whether `reason` is about the person's own machine (`words/2` takes its name)."
  def viewer_reason?(reason),
    do:
      reason in [
        :viewer_unknown,
        :viewer_offline,
        :viewer_unsupported,
        :viewer_needs_update,
        :viewer_not_opened,
        :viewer_expired,
        :viewer_busy,
        :closed_there
      ]

  # --- the count, held in one place so two opens cannot both take the last ---

  @impl true
  def init(nil), do: {:ok, %{}}

  @impl true
  def handle_call({:open, machine_id, viewer, viewer_pid}, _from, state) do
    if count(machine_id) >= @max_per_machine do
      {:reply, {:error, :busy}, state}
    else
      id = Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false)

      case DynamicSupervisor.start_child(
             Loopyard.Screens.Supervisor,
             {Session, %{id: id, machine: machine_id, viewer: viewer, pid: viewer_pid}}
           ) do
        {:ok, pid} -> {:reply, {:ok, id, pid}, state}
        _ -> {:reply, {:error, :failed}, state}
      end
    end
  end
end
