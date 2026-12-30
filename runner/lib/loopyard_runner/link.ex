defmodule LoopyardRunner.Link do
  @moduledoc """
  The runner's one connection to its mothership.

  The runner dials out (so it works from behind NAT, and the mothership never
  needs a way in), and both sides exchange `Loopyard.Wire` terms over Tether
  (`Loopyard.Wire.Shapes`). It dials one of three ways, and everything after
  the dial is the same:

    * `socket:`, a mothership on the same machine: a Unix socket in a folder
      only this user can open, the join token proven as the shared secret
      without being sent.
    * `link:` `{host, port}`, the server's machine link, directly: TLS 1.3.
      Each end is known by its key. The server shows its own certificate, and
      the runner checks the key in it against the pin it joined with
      (`Loopyard.Pin`) inside the TLS handshake (`pinned/3`), before it
      shows its own: what fails the check learns nothing of this machine,
      not even its certificate. The runner shows the certificate of this
      machine's key (`key:`, `LoopyardRunner.MachineKey`), and the server
      looks that key up among its machines. Nothing secret crosses.
    * `relay:` `{host, port}`, the server's address at the relay: the same
      link, keys and all, carried sealed. The runner names the link's
      protocol in its TLS hello (ALPN), which is how the server's end of the
      relay tells it from a browser; the relay reads nothing of it. The
      server lets a machine in this way only while its remote access is paid
      for, and says so when it does not (`:needs_remote_access`).

  A runner that has both prefers the machine link: it dials that first, falls
  back to the relay when it cannot reach it for 15 seconds, and while on
  the relay tries the machine link again every minute beside the link
  it has, moving over only once the direct one is up, so a laptop that comes
  home is linked directly again without a gap. The server tells the runner
  where its relay is as it attaches (`{:relay_at, address}`,
  `LoopyardRunner.RelayAt`), so a runner that joined at home finds it away.

  The machine link may be at more than one address: the server says every
  one it listens at as the runner attaches and whenever they change
  (`{:link_at, addresses}`, `LoopyardRunner.LinkAt`), and the address given
  at join (`link:`) is kept beside them. The runner dials them in turn, the
  one that last worked first, each for its share of the 15 seconds and at
  least five (`slice/1`), and falls back to the relay once none has come
  up; from the relay each minute's try goes through them the same way. So
  a server that moved to another address, or has two, is found again
  directly by itself. The relay is still tried after 15 seconds with up to
  three addresses, five more for each past the third: at most eight are
  tried (the one that last worked, six the server said, the one given at
  join), so 40 seconds at worst. Each is only a hint: what answers there is
  held to the server's key before anything is said, and one that takes the
  connection and never answers holds it for its share of the time only.

  Over Tether, what arrives is checked by `LoopyardRunner.Link.Handler`
  against `Loopyard.Wire.Shapes`, and Tether keeps each connection up
  (heartbeats, reconnects); this module chooses the way and acts on what
  arrives.

  Two ways it stops being let in, each said once in a plain line, not in
  Tether's words:

    * **Removed.** An owner removed this machine: the server says so
      (`{:removed, server}`) before it closes the link. The runner logs
      "<server> removed this Mac.", dials no more, and hands the rest to
      `gone:` (the program forgets this machine's key and stops, taking
      itself off what starts it at login, `Loopyard.Application`).
    * **Not known.** The server does not know this machine's key (its
      home was restored from before this Mac joined, it was removed while
      this Mac was away, or another server answers at the address with the
      same key): it says so once, and asks again every five minutes,
      quietly, in case it is the server that changes.

  A runner elsewhere says its build in its hello, and takes the server's
  when the server says it runs another (`{:run_build, ...}`): over this
  link, tried, and gone back from by itself when it does not prove itself
  (`LoopyardRunner.Upgrade`). It switches only when no process runs here,
  or when an owner pressed Update now, which stops them.

  While the link is down nothing is queued here: every process keeps its own
  unacknowledged output, and the mothership asks each one to resume once the
  link is back. The mothership does the same for input, which it numbers and
  sends again until told it was written. So this module holds no state worth
  saving, and losing it loses nothing.
  """
  use GenServer
  require Logger

  alias Loopyard.Wire
  alias Loopyard.Wire.Shapes
  alias LoopyardRunner.Link.Handler
  alias LoopyardRunner.{CodexSignIn, Files, LinkAt, OS, Peek, Ports, Proc, Procs, RelayAt}

  @backoff_min 500
  @backoff_max 10_000
  # How long the machine link has to come up before the relay is tried.
  @direct_ms 15_000
  # Each of its addresses has a share of that, and at least this long.
  @address_ms 5_000
  # How often the machine link is tried again while on the relay.
  @return_ms 60_000
  # How often the way is looked at.
  @tick_ms 1_000
  # A machine the mothership leads fetches what it named and could not
  # fetch before, hourly. One it does not lead looks at each coding agent
  # for a newer release once a day at most
  # (`LoopyardRunner.Tools.roll_forward_all/1`): asked hourly, so a machine
  # asleep at the hour catches up soon after it wakes. The first look waits
  # a few minutes, out of the way of a start.
  @look_ms :timer.hours(1)
  @first_look_ms :timer.minutes(5)
  # How long a removed machine's runner takes, at most, to remove what a
  # move had written here before it stops.
  @tidy_ms :timer.minutes(10)
  # How long a runner whose key the server does not know waits between asks.
  @unknown_ms 5 * 60_000

  def start_link(opts) do
    {name, opts} = Keyword.pop(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc "Send a term to the mothership if the link is up; otherwise drop it."
  def push(term), do: GenServer.cast(__MODULE__, {:push, term})

  @doc "Whether the link is up."
  def up?(server \\ __MODULE__), do: GenServer.call(server, :up?)

  @doc "How it is linked now: `:local`, `:direct`, `:relayed`, or nil while it is not."
  def way(server \\ __MODULE__), do: GenServer.call(server, :way)

  # --- server ---

  @impl true
  def init(opts) do
    state = %{
      url: Keyword.fetch!(opts, :url),
      token: Keyword.get(opts, :token),
      key: Keyword.get(opts, :key),
      pin: Keyword.get(opts, :pin),
      machine: Keyword.fetch!(opts, :machine),
      socket: Keyword.get(opts, :socket),
      # The machine link's address given at join, never forgotten, and the
      # ones the server said, the one that last worked first
      # (`LoopyardRunner.LinkAt`). `link` is the one in use or being
      # dialled; `left`, the others still to try before the relay.
      seed: Keyword.get(opts, :link),
      links: Keyword.get(opts, :links, []),
      link: nil,
      left: [],
      relay: Keyword.get(opts, :relay),
      # How long the machine link has, and how often it is tried again from
      # the relay (`@direct_ms`, `@return_ms`; shorter in tests).
      direct_ms: Keyword.get(opts, :direct_ms, @direct_ms),
      address_ms: Keyword.get(opts, :address_ms, @address_ms),
      return_ms: Keyword.get(opts, :return_ms, @return_ms),
      unknown_ms: Keyword.get(opts, :unknown_ms, @unknown_ms),
      # What the server is called, for the lines a person reads; its
      # address when it was never said.
      server: Keyword.get(opts, :server),
      # Told when an owner removed this machine (`removed/2`), with the
      # server's name: the program's to act on. Nil, and the link only
      # stops (a runner used as a library, a test).
      gone: Keyword.get(opts, :gone),
      # What turning start at login on writes when this Mac has no launchd
      # agent for the runner yet (`LoopyardRunner.Login.spec/3`); nil for
      # the runner the server starts on its own machine, whose life is the
      # server's.
      login: Keyword.get(opts, :login),
      # The installed program and its build (`LOOPYARD_EXE`,
      # `LOOPYARD_BUILD`), for taking the server's build
      # (`LoopyardRunner.Upgrade`); nil from a checkout, which is not
      # updated. `kept` says whether something starts this runner again
      # when it stops (launchd), and `restart` stops it to switch.
      exe: Keyword.get(opts, :exe, System.get_env("LOOPYARD_EXE")),
      build: Keyword.get(opts, :build, LoopyardRunner.Upgrade.own()),
      kept: Keyword.get(opts, :kept, &LoopyardRunner.Upgrade.kept?/0),
      restart: Keyword.get(opts, :restart, fn -> System.stop(0) end),
      deadline_s: Keyword.get(opts, :deadline_s, LoopyardRunner.Upgrade.deadline_s()),
      # The server's build on its way here: `%{build, sha, size, now,
      # phase}`, the phase `:taking`, `:staged`, `:switching` or `:ready`
      # (waiting for a start by hand); nil when there is none.
      upgrade: nil,
      # The runner the server starts on its own machine, told the server's
      # program is another build (`{:restart, build, how}`): `%{build, now}`
      # while it waits to stop for the server to start the new one.
      replacing: nil,
      # Fetching the versions the mothership names: `{ref, again?}`, or nil.
      catching_up: nil,
      opts: Keyword.take(opts, [:catch_up]),
      # When the processes were last counted for a staged build.
      counted: 0,
      # Removed: nothing is dialled again.
      removed: false,
      # Not let in by its key: false, or the way it waits to dial again.
      unknown: false,
      # Whether it was turned away as another version: false, or `true`
      # while it brings itself up to the server's, `:failed` when that did
      # not work, `:told` when it is not its to do (the local runner).
      updating: false,
      # This start of the runner, as the server tells runs apart.
      run: 12 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false),
      # The connection it keeps, which way it goes, and its
      # `Tether.watch/1` (its messages carry it).
      peer: nil,
      on: nil,
      watch: nil,
      up: false,
      # Since when it has been dialling the way it is on without being up.
      since: now(),
      # A dial of the machine link while on the relay: `{peer, watch, since,
      # address}`, and the addresses still to try this time.
      trial: nil,
      trial_left: [],
      next_trial: now() + Keyword.get(opts, :return_ms, @return_ms),
      # Not before then is the relay dialled again (the server said no).
      relay_again: 0,
      # Turned away through the relay, and not let in since: dialling it
      # again is not news until the server lets it in.
      turned_away: false,
      facts: facts(),
      # What was said about not reaching the mothership since it was last
      # up, so an outage is a line or two in the log, not one every second.
      said: MapSet.new()
    }

    state =
      case candidates(state) do
        [first | rest] -> %{state | link: first, left: rest}
        [] -> state
      end

    send(self(), :connect)
    Process.send_after(self(), :tick, @tick_ms)
    Process.send_after(self(), :look_for_updates, @first_look_ms)
    {:ok, state}
  end

  @impl true
  def handle_call(:up?, _from, state), do: {:reply, state.up, state}
  def handle_call(:way, _from, state), do: {:reply, state.up && state.on, state}
  def handle_call(:peer, _from, state), do: {:reply, state.up && state.peer, state}

  @doc false
  # What arrived over Tether, from `LoopyardRunner.Link.Handler`.
  def arrived(term, peer), do: GenServer.cast(peer.assigns[:link] || __MODULE__, {:arrived, term})

  @impl true
  def handle_cast({:push, term}, state), do: {:noreply, send_term(state, term)}
  def handle_cast({:arrived, term}, state), do: {:noreply, act(term, state)}

  @impl true
  def handle_info(:connect, %{peer: nil} = state) do
    cond do
      state.socket -> {:noreply, dial(state, :local)}
      state.link -> {:noreply, dial(state, :direct)}
      true -> {:noreply, dial(state, :relayed)}
    end
  end

  def handle_info(:connect, state), do: {:noreply, state}

  def handle_info(:promote, state), do: {:noreply, promote(state)}

  def handle_info(:look_for_updates, state) do
    Process.send_after(self(), :look_for_updates, @look_ms)
    # On the same hourly look: what arrived for a move that is not going on.
    Task.start(fn -> LoopyardRunner.Pack.sweep() end)
    link = self()

    cond do
      # Led by the mothership: what it named and could not be fetched
      # before is tried again.
      LoopyardRunner.Tools.led?() ->
        {:noreply, catch_up(state)}

      Application.get_env(:loopyard_runner, :roll_forward, true) ->
        LoopyardRunner.Tools.roll_forward_all(fn _ -> send(link, :tools_changed) end)
        {:noreply, state}

      true ->
        {:noreply, state}
    end
  end

  def handle_info({:caught_up, ref}, %{catching_up: {ref, again?}} = state) do
    state = send_term(%{state | catching_up: nil}, {:tools, LoopyardRunner.Tools.report()})
    {:noreply, if(again?, do: catch_up(state), else: state)}
  end

  def handle_info({:caught_up, _ref}, state), do: {:noreply, state}

  def handle_info(:tools_changed, state),
    do: {:noreply, send_term(state, {:tools, LoopyardRunner.Tools.report()})}

  def handle_info(:tick, state) do
    Process.send_after(self(), :tick, @tick_ms)

    {:noreply,
     state
     |> not_known()
     |> fall_back()
     |> try_direct()
     |> end_trial()
     |> relay_again()
     |> idle_yet()}
  end

  # The wait of a runner whose key was not known is over: it asks again.
  def handle_info({:ask_again, way}, %{unknown: way, peer: nil, removed: false} = state),
    do: {:noreply, dial(state, way)}

  def handle_info({:ask_again, _way}, state), do: {:noreply, state}

  def handle_info({:tether, ref, :up}, %{watch: ref} = state),
    do: {:noreply, attached(%{state | up: true, unknown: false})}

  # The machine link came up while on the relay: it is the link from now.
  def handle_info({:tether, ref, :up}, %{trial: {peer, ref, _since, address}} = state) do
    Logger.info("runner: #{where(address)} answers directly again; leaving the relay")
    state = stop(state)

    {:noreply,
     attached(%{
       state
       | peer: peer,
         watch: ref,
         on: :direct,
         up: true,
         trial: nil,
         trial_left: [],
         link: address
     })}
  end

  def handle_info({:tether, ref, :down}, %{watch: ref, up: true} = state) do
    Logger.warning("runner: link down (the connection closed); processes keep running")
    {:noreply, %{state | up: false, since: now()}}
  end

  # Another client came in as this machine, and Tether gave it this
  # runner's place; that connection is over and is not made again. This one
  # stays away for a while, then dials afresh: when the other has gone, it
  # is back.
  def handle_info({:tether, ref, :replaced}, %{watch: ref, peer: peer} = state) do
    Logger.warning(
      "runner: another runner attached as #{state.machine}; trying again in #{div(@backoff_max, 1000)} s"
    )

    Process.send_after(self(), {:redial, peer}, @backoff_max)
    {:noreply, %{state | up: false}}
  end

  def handle_info({:tether, _ref, _status}, state), do: {:noreply, state}

  # The replaced connection is kept until now, so what it says of itself
  # (`Tether.info/1`) is true while this waits.
  def handle_info({:redial, peer}, %{peer: peer} = state),
    do: {:noreply, state |> stop() |> dial(state.on, rejoin: true)}

  def handle_info({:redial, _peer}, state), do: {:noreply, state}

  # What answered at an address did not show the server's key (`pinned/2`).
  def handle_info({:not_the_server, where}, state) do
    {:noreply,
     say(
       state,
       "what answered at #{where} did not prove it holds the key this runner joined " <>
         "(#{state.pin}); nothing was sent to it"
     )}
  end

  # The server's build is in place of this one's: stop, for it to start.
  def handle_info({:updated, :ok}, state) do
    Logger.warning(
      "runner: this machine now has the server's build of Loopyard; stopping so it starts " <>
        "(launchd starts it again where `runner install` keeps it going; otherwise run the " <>
        "same command again)"
    )

    System.stop(0)
    {:noreply, state}
  end

  def handle_info({:updated, {:error, text}}, state) do
    Logger.warning(
      "runner: could not bring this machine up to the server's version: #{text}. " <>
        "Put the server's loopyard file on this machine and start the runner again"
    )

    {:noreply, %{state | updating: :failed}}
  end

  # The server's build, taken over the link (`LoopyardRunner.Upgrade.take/6`).
  def handle_info({:taken, sha, result}, %{upgrade: %{sha: sha} = upgrade} = state) do
    case result do
      :ok ->
        Logger.info("runner: build #{upgrade.build} taken and checked; it is tried when idle")
        {:noreply, gate(%{state | upgrade: %{upgrade | phase: :staged}})}

      {:cut, text} ->
        Logger.warning("runner: taking build #{upgrade.build} stopped: #{text}; it resumes")
        Process.send_after(self(), {:retake, sha}, 2_000)
        {:noreply, %{state | upgrade: %{upgrade | phase: :cut}}}

      {:gone, text} ->
        Logger.info("runner: build #{upgrade.build} is not taken: #{text}")
        {:noreply, %{state | upgrade: nil}}

      {:error, text} ->
        Logger.warning("runner: build #{upgrade.build} is not taken: #{text}")
        LoopyardRunner.Upgrade.refuse(state.exe, state.build, upgrade.build, sha, text)
        {:noreply, %{state | upgrade: nil} |> report()}
    end
  end

  def handle_info({:taking, sha, bytes}, %{upgrade: %{sha: sha} = upgrade} = state) do
    {:noreply,
     send_term(
       state,
       {:update,
        %{"state" => "taking", "build" => upgrade.build, "done" => bytes, "size" => upgrade.size}}
     )}
  end

  # A transfer cut short resumes from its last whole part once the link is
  # up; while it is down, the server's offer at the next hello resumes it.
  def handle_info(
        {:retake, sha},
        %{upgrade: %{sha: sha, phase: :cut} = upgrade, up: true} = state
      ),
      do: {:noreply, take(state, upgrade.build, sha, upgrade.size, upgrade.now)}

  def handle_info({:retake, _sha}, state), do: {:noreply, state}

  def handle_info(:restart, state) do
    state.restart.()
    {:noreply, state}
  end

  def handle_info(_message, state), do: {:noreply, state}

  # --- choosing the way ---

  # Why the server would not have this runner, when it is something no
  # dialling again changes, said once in plain words (the program keeps
  # Tether's own words for these out of its log: `LoopyardRunner.CLI`).
  #
  # Its key not known: it is no machine of that server's (now). Then the
  # link is let go, and asked again every five minutes rather than every
  # few seconds, in case it is the server that changes
  # (`handle_info({:ask_again, way}, _)`).
  defp not_known(%{peer: peer, up: false, removed: false} = state) when peer != nil do
    case Tether.info(peer) do
      {:ok, %{dial_error: {:refused, :not_allowed}}} ->
        if state.unknown == false do
          Logger.warning(
            "runner: #{server(state)} does not know this Mac's key, so it is not let in: it " <>
              "was removed there, or that Loopyard was set up again. Asking again every " <>
              "#{div(state.unknown_ms, 60_000)} minutes. To join it again, run the command " <>
              "from its Add a machine page on this Mac."
          )
        end

        way = state.on
        Process.send_after(self(), {:ask_again, way}, state.unknown_ms)
        state |> stop() |> end_trial(:now) |> Map.put(:unknown, way)

      {:ok, %{dial_error: {kind, _theirs, _hint}}}
      when kind in [:no_common_version, :no_common_revision] ->
        say(
          state,
          "this Mac's Loopyard and #{server(state)}'s are versions too far apart to link. " <>
            "Put #{server(state)}'s loopyard program on this Mac and start the runner again"
        )

      _ ->
        state
    end
  end

  defp not_known(state), do: state

  defp server(%{server: server}) when is_binary(server), do: server

  defp server(%{url: url}) do
    case URI.parse(url) do
      %URI{host: host} when is_binary(host) -> "The Loopyard at " <> host
      _ -> "The Loopyard"
    end
  end

  # The machine link has not come up at this address for its share of the
  # time: the next address; after the last, the relay if there is one, or
  # round again from the first.
  defp fall_back(%{on: :direct, up: false, unknown: false, removed: false} = state) do
    cond do
      now() - state.since <= slice(state) ->
        state

      state.left != [] ->
        [next | rest] = state.left
        Logger.info("runner: no answer at #{where(state.link)}; trying #{where(next)}")
        state |> stop() |> Map.merge(%{link: next, left: rest}) |> dial(:direct)

      state.relay != nil ->
        Logger.warning(
          "runner: cannot reach #{tried(state)} directly; linking through the relay at " <>
            where(state.relay)
        )

        state |> stop() |> dial(:relayed)

      length(candidates(state)) > 1 ->
        [first | rest] = candidates(state)
        state = say(state, "no answer directly at #{tried(state)}; trying each again in turn")
        state |> stop() |> Map.merge(%{link: first, left: rest}) |> dial(:direct)

      # One address and no relay: Tether goes on dialling it.
      true ->
        state
    end
  end

  defp fall_back(state), do: state

  # On the relay, the machine link is dialled now and then beside it: each
  # of its addresses in turn, then not again until the next minute.
  defp try_direct(%{on: :relayed, trial: nil, unknown: false, removed: false} = state) do
    cond do
      state.trial_left != [] ->
        [next | rest] = state.trial_left
        trial(state, next, rest)

      now() >= state.next_trial ->
        case candidates(state) do
          [first | rest] -> trial(%{state | next_trial: now() + state.return_ms}, first, rest)
          [] -> state
        end

      true ->
        state
    end
  end

  defp try_direct(state), do: state

  defp trial(state, address, rest) do
    {:ok, peer} = connect(%{state | link: address}, :direct, [])
    %{state | trial: {peer, Tether.watch(peer), now(), address}, trial_left: rest}
  end

  defp end_trial(%{trial: {peer, ref, since, _address}} = state) do
    if now() - since > slice(state) do
      Tether.unwatch(ref)
      quit(peer)
      %{state | trial: nil}
    else
      state
    end
  end

  defp end_trial(state), do: state

  defp end_trial(%{trial: {peer, ref, _since, _address}} = state, :now) do
    Tether.unwatch(ref)
    quit(peer)
    %{state | trial: nil, trial_left: []}
  end

  defp end_trial(state, :now), do: state

  # The machine link's addresses in the order they are tried: those the
  # server said, the one that last worked first, then the one given at
  # join.
  defp candidates(state),
    do: Enum.uniq(Enum.reject(state.links ++ [state.seed], &is_nil/1))

  # How long each address has to come up: its share of `direct_ms`, and at
  # least `address_ms`. One address has all of it, as before there were
  # more; the relay is tried after `max(direct_ms, address_ms * n)`.
  defp slice(state) do
    n = max(length(candidates(state)), 1)
    max(div(state.direct_ms, n), min(state.address_ms, state.direct_ms))
  end

  defp tried(state), do: state |> candidates() |> Enum.map_join(", ", &where/1)

  # The machine link came up at `address`: it is tried first from now, and
  # the others after it, in their order.
  defp worked(state, address) do
    links = Enum.take(Enum.uniq([address | state.links]), LinkAt.most() + 1)
    if links != state.links, do: LinkAt.keep(links)
    state = %{state | links: links}
    %{state | left: candidates(state) -- [address]}
  end

  defp relay_again(
         %{on: :relayed, peer: nil, relay: relay, unknown: false, removed: false} = state
       )
       when relay != nil do
    if now() >= state.relay_again, do: dial(state, :relayed), else: state
  end

  defp relay_again(state), do: state

  # Tether dials, and dials again whenever the link drops; this hears
  # about it through `watch`. `rejoin:` after this runner was replaced: the
  # server lets it in only once the other has gone, and Tether keeps asking
  # until then.
  defp dial(state, way, opts \\ []) do
    {:ok, peer} = connect(state, way, opts)
    %{state | peer: peer, on: way, watch: Tether.watch(peer), up: false, since: now()}
  end

  defp connect(state, way, opts) do
    hello = %{machine: state.machine, run: state.run}
    hello = if opts[:rejoin], do: Map.put(hello, :rejoin, true), else: hello

    Tether.connect(
      transport(state, way) ++
        [
          protocol: Shapes.protocol(),
          versions: Shapes.versions(),
          handler: Handler,
          hello: hello,
          assigns: %{link: self()},
          max_frame_bytes: Shapes.max_frame_bytes(),
          max_casts: 50_000,
          max_streams: Shapes.max_streams(),
          stream_window_bytes: Shapes.stream_window_bytes(),
          max_streams_bytes: Shapes.max_streams_bytes(),
          backoff_ms: {@backoff_min, @backoff_max}
        ]
    )
  end

  # The connection it keeps is let go (a way given up, or replaced).
  defp stop(%{peer: nil} = state), do: state

  defp stop(state) do
    Tether.unwatch(state.watch)
    quit(state.peer)
    %{state | peer: nil, watch: nil, up: false}
  end

  defp quit(peer) do
    Process.unlink(peer)
    Process.exit(peer, :shutdown)
  end

  defp transport(state, :local),
    do: [transport: :local, path: state.socket, secret: state.token]

  # TLS 1.3, Tether's default link. Neither end is known by who signed its
  # certificate, so Tether is told `anyone: true`: the checks it cannot see
  # are this runner's of the server's key (`pinned/3`, in the handshake)
  # and the server's of this machine's (`Loopyard.RunnerLink`).
  defp transport(state, :direct), do: tls(state, state.link, [])

  # Through the relay, the hello names the protocol, for the server's end
  # of the relay to hand it to the machine link.
  defp transport(state, :relayed),
    do: tls(state, state.relay, alpn_advertised_protocols: [Shapes.protocol()])

  defp tls(state, {host, port} = address, socket) do
    [
      transport: :tls,
      host: host,
      port: port,
      anyone: true,
      socket:
        [certs_keys: LoopyardRunner.MachineKey.certs_keys(state.key)] ++
          held_to(state.pin, {self(), where(address)}) ++ socket
    ]
  end

  @doc """
  The TLS options that hold a server to `pin`, for `:ssl` (or Tether's
  `socket:`) on the side that dials. `told` is `{pid, where}`: the pid
  hears `{:not_the_server, where}` when what answered is refused.
  """
  def held_to(pin, told),
    do: [verify: :verify_peer, cacerts: [], verify_fun: {&__MODULE__.pinned/3, {pin, told}}]

  @doc false
  # TLS's check of each certificate the server shows, as it shows it. In
  # TLS 1.3 the server's certificate comes before this side's, so a server
  # refused here ends the handshake before it is shown this machine's
  # certificate, and before anything is said. Every certificate shown must
  # carry the pinned key: the machine link shows only its own, which
  # nobody signed. TLS still checks that the server holds that key.
  def pinned(_certificate, {:extension, _}, state), do: {:unknown, state}

  def pinned(certificate, _event, {pin, {link, where}} = state) do
    der = :public_key.pkix_encode(:OTPCertificate, certificate, :otp)

    if Loopyard.Pin.matches?(der, pin) do
      {:valid, state}
    else
      send(link, {:not_the_server, where})
      {:fail, :not_the_server}
    end
  end

  defp where({host, port}), do: RelayAt.text({host, port})
  defp where(path) when is_binary(path), do: path

  # Said once since the link was last up.
  defp say(state, why) do
    if MapSet.member?(state.said, why) do
      state
    else
      Logger.warning("runner: cannot reach the mothership: #{why}")
      %{state | said: MapSet.put(state.said, why)}
    end
  end

  # Linked directly: that address is tried first from now on.
  defp attached(state), do: state |> direct_worked() |> greet()

  # Asking through the relay again after being turned away: the server's
  # answer says whether it is in (`{:relay_at, _}` when let in), so the log
  # has the refusal once, not a line for every try.
  defp greet(%{on: :relayed, turned_away: true} = state), do: hello(state)

  # Turned away as another version, and asking again: not news either.
  defp greet(%{updating: updating} = state) when updating != false, do: hello(state)

  defp greet(state) do
    say_attached(state)
    hello(%{state | said: MapSet.new(), turned_away: false})
  end

  defp direct_worked(%{on: :direct, link: link} = state) when link != nil,
    do: worked(state, link)

  defp direct_worked(state), do: state

  defp say_attached(state) do
    via =
      case state.on do
        :local -> state.socket
        :direct -> where(state.link) <> ", directly"
        :relayed -> where(state.relay) <> ", through the relay"
      end

    Logger.info(
      "runner: attached to #{via} as #{state.machine}" <>
        if(roots = LoopyardRunner.roots(),
          do: "; agents may be started in #{Enum.join(roots, ", ")}",
          else: ""
        )
    )
  end

  defp hello(state) do
    state
    |> send_term(
      {:hello, state.machine, Wire.version(), Procs.rows(),
       facts(state) |> login(state) |> program(state) |> tools()}
    )
    # The ports open now, for a mothership that has just started or that
    # missed what was said while the link was down.
    |> send_term({:ports, Ports.rows()})
    # Proposals still waiting for the person, for a mothership that has
    # just started (it keeps none) or missed one while the link was down.
    |> then(&Enum.reduce(Ports.proposals(), &1, fn p, st -> send_term(st, p) end))
  end

  # --- what arrives ---

  defp act({:start, id, spec}, state), do: send_term(state, Procs.start(id, spec))
  defp act({:input, id, n, data}, state), do: gone(Proc.input(id, n, data), id, state)
  defp act({:stop, id}, state), do: gone(Proc.stop(id), id, state)

  # A version of a coding agent did not start here (or, `false`, it was not
  # the version's fault after all): passed over until a newer one comes.
  defp act({:bad_version, program, version, bad?}, state) do
    LoopyardRunner.Tools.mark(program, version, bad?)
    send_term(state, {:tools, LoopyardRunner.Tools.report()})
  end

  # The versions of each coding agent the mothership names for every
  # machine: kept, and fetched in the background, one look at a time; what
  # the machine has then is said (`tools`). While it is said, the machine
  # looks for no release by itself (`LoopyardRunner.Tools.follow/1`).
  defp act({:harness, versions}, state) do
    LoopyardRunner.Tools.follow(versions)
    catch_up(state)
  end

  # An account's sign-in as the server has it now, or nil when it has no
  # business here. One this machine renewed itself since is handed back.
  defp act({:sign_in, "codex" = kind, account, auth}, state) when is_binary(account) do
    case CodexSignIn.given(account, auth) do
      nil -> state
      newer -> send_term(state, {:sign_in, kind, account, newer})
    end
  end

  defp act({:sign_in, _kind, _account, _auth}, state), do: state

  # Asked for one this runner does not have. Its keeper gone too, it was
  # killed with everything here, or the machine restarted: said as the end it
  # is, so the server can start the agent again. Else only that it is unknown
  # here: it may still run, and a second one would do its work twice.
  defp act({:resume, id, seq}, state) do
    with :gone <- Proc.resume(id, seq) do
      keeper = LoopyardRunner.Systems.keeper()

      if keeper && keeper.ended?(id),
        do: send_term(state, {:exited, id, seq + 1, 137, ""}),
        else: send_term(state, {:gone, id})
    else
      _ -> state
    end
  end

  defp act({:ack, id, seq}, state) do
    Proc.ack(id, seq)
    state
  end

  # Only for a process this runner is running: a file is never read for a
  # name it does not know.
  defp act({:peek, id, ref, path}, state) do
    if Proc.here?(id),
      do: send_term(state, {:peeked, id, ref, Peek.tail(path)}),
      else: send_term(state, {:gone, id})
  end

  # A question about packing a folder or unpacking one here
  # (`LoopyardRunner.Pack.ask/2`): answered when it is worked out, which
  # for a big folder takes a while, so not in this process.
  defp act({:pack, ref, op, params}, state) do
    link = self()

    Task.start(fn ->
      answer =
        try do
          LoopyardRunner.Pack.ask(op, params)
        rescue
          error -> %{"ok" => false, "why" => Exception.message(error)}
        catch
          _, _ -> %{"ok" => false, "why" => "It could not be worked out."}
        end

      GenServer.cast(link, {:push, {:packed, ref, answer}})
    end)

    state
  end

  # Files a person attached, kept for what runs here to open. Nothing is
  # said back: the mothership sends a file again with any message that
  # speaks of it, until that message is taken.
  defp act({:files, owner}, state), do: filed(Files.home(owner), "make a folder", state)

  defp act({:file, owner, name, bytes}, state),
    do: filed(Files.put(owner, name, bytes), "keep an attached file", state)

  defp act({:unfile, owner, name}, state),
    do: filed(Files.drop(owner, name), "remove an attached file", state)

  # This runner and the mothership are from different versions of Loopyard.
  # One on another machine takes the server's build and starts again
  # (`LoopyardRunner.Update`), once; the server replaces the one on its own
  # machine itself.
  defp act({:unwelcome, wire}, %{on: on, updating: false} = state) when on != :local do
    Logger.warning(
      "runner: turned away: this runner speaks version #{Wire.version()} and the mothership " <>
        "speaks #{wire}; fetching the server's build"
    )

    link = self()
    url = fetch_from(state)
    exe = System.get_env("LOOPYARD_EXE")

    Task.start(fn ->
      send(link, {:updated, LoopyardRunner.Update.replace(exe, url, state.pin)})
    end)

    %{state | updating: true}
  end

  # Otherwise it keeps asking (Tether dials again, at most ten seconds
  # apart), and is told the same each time: the mothership may be the one
  # that changes. Said once.
  defp act({:unwelcome, wire}, %{updating: false} = state) do
    Logger.warning(
      "runner: turned away: this runner speaks version #{Wire.version()} and the " <>
        "mothership speaks #{wire}. Put the mothership's loopyard file on this machine and " <>
        "start the runner again"
    )

    %{state | updating: :told}
  end

  defp act({:unwelcome, _wire}, state), do: state

  # The server runs another build than this runner's: take it over this
  # link, try it, and go back by itself if it does not prove itself
  # (`LoopyardRunner.Upgrade`). Not for the runner the server starts on its
  # own machine, nor one from a checkout, nor while this one is on trial.
  # A build refused here is said again, not taken, until another build is
  # offered or an owner presses Try again (`:retry`). `:now` is Update now:
  # switch even with processes running, which stops them.
  defp act({:run_build, build, sha, size, how}, state) do
    upgrade = state.upgrade
    exe = state.exe

    cond do
      not upgradable?(state) or build == state.build ->
        state

      LoopyardRunner.Upgrade.on_trial?(exe, state.build) ->
        state

      how != :retry and LoopyardRunner.Upgrade.refused?(exe, sha) ->
        report(state)

      upgrade != nil and upgrade.sha == sha and upgrade.phase == :cut ->
        take(state, build, sha, size, upgrade.now or how == :now)

      upgrade != nil and upgrade.sha == sha ->
        state = %{state | upgrade: %{upgrade | now: upgrade.now or how == :now}}
        if upgrade.phase == :staged, do: gate(state), else: state

      upgrade != nil and upgrade.phase in [:taking, :switching] ->
        state

      # Another build than the one refused, or Try again: the refusal is
      # over.
      true ->
        LoopyardRunner.Upgrade.forget_refusal(exe)
        take(state, build, sha, size, how == :now)
    end
  end

  # The runner the server starts on its own machine (`--socket`): the
  # server's program is now `build`, another than this one. It stops once
  # every process here is held by a keeper and none waits on an answer
  # (`Procs.waits_for/0`), or at once for Update now, and the server starts
  # the new program, whose kernel runs the new runner, which takes the
  # processes back. Until then it says what it waits for.
  defp act({:restart, build, how}, %{socket: socket} = state) when is_binary(socket) do
    cond do
      build == state.build ->
        state

      match?(%{phase: :stopping}, state.replacing) ->
        state

      true ->
        now? = how == :now or (state.replacing != nil and state.replacing.now)
        replace_gate(%{state | replacing: %{build: build, now: now?, phase: :waiting}})
    end
  end

  defp act({:restart, _build, _how}, state), do: state

  # The server saw this build attach. It says so within a second, and a
  # program that ends soon after is to be gone back from: on trial, it is
  # the program once it has stayed up for a while. (The trial's own end is
  # minutes away, `LoopyardRunner.Upgrade`.)
  defp act({:build_good, build}, %{build: build} = state) do
    case Application.get_env(:loopyard_runner, :settle_ms, 30_000) do
      0 -> promote(state)
      ms -> Process.send_after(self(), :promote, ms) && state
    end
  end

  defp act({:build_good, _build}, state), do: state

  # Turned away through the relay (its remote access is not paid for):
  # said once, and the relay is left alone for a while rather than asked
  # every few seconds. The machine link goes on being tried.
  defp act({:refused, :needs_remote_access}, %{on: :relayed} = state) do
    state
    |> say(
      "the server turned this machine away through the relay: linking through the relay " <>
        "needs its remote access, which is not paid for. On its own network it links " <>
        "directly, for free; trying both again every minute"
    )
    |> stop()
    |> Map.merge(%{relay_again: now() + state.return_ms, turned_away: true})
  end

  defp act({:refused, _reason}, state), do: state

  # An owner removed this machine: said once, in plain words; nothing is
  # dialled again, and the program is told (`gone:`), to forget this
  # machine's key and stop.
  defp act({:removed, server}, state) do
    Logger.warning("runner: #{server} removed this Mac.")
    # Its shells end with it; its agents' processes end as the program
    # stops (`LoopyardRunner.Program.gone/2`).
    LoopyardRunner.Shell.end_all()
    # What a move was writing here goes too: nobody is left to ask for it
    # to be taken away, and nothing half-arrived stays on this disk.
    # Waited for before the program stops: it does not start again to go on.
    gone = state.gone

    Task.start(fn ->
      LoopyardRunner.Pack.sweep(wait: @tidy_ms)
      if gone, do: gone.(server)
    end)

    state |> stop() |> Map.merge(%{removed: true, on: nil, trial: nil})
  end

  # An owner turned starting at login on or off on this machine's page.
  # Done here, at once (a few quick launchctl calls), and what launchd says
  # then goes back, so the page shows what is true rather than what was
  # asked. This process keeps running either way (`LoopyardRunner.Login`).
  defp act({:set_login, on}, %{socket: nil} = state),
    do: send_term(state, {:login, LoopyardRunner.Login.set(:runner, on, state.login)})

  defp act({:set_login, _on}, state), do: state

  # An owner turned keeping this machine awake on or off on its page, or
  # the server said what it holds as this runner attached: done at once
  # (`LoopyardRunner.Awake`), and kept for the next start. `--no-awake`
  # here refuses it whatever this says.
  defp act({:set_awake, on}, state) do
    LoopyardRunner.Awake.set(on)
    state
  end

  # Where the server is through the relay now, kept for the next start too.
  defp act({:relay_at, text}, state) do
    state =
      if state.turned_away do
        say_attached(state)
        %{state | said: MapSet.new(), turned_away: false}
      else
        state
      end

    relay =
      case text && LoopyardRunner.CLI.address(text) do
        {:ok, address} -> address
        _ -> nil
      end

    if relay != state.relay do
      RelayAt.keep(relay && RelayAt.text(relay))
      Logger.info("runner: the server is reached through the relay at #{text || "nowhere now"}")
    end

    %{state | relay: relay}
  end

  # Every address the server's machine link is at now. The one this runner
  # last reached it at stays first, even when the server does not name it
  # (a name, a forwarded port); the rest are the server's, in its order.
  # An empty list says nothing: the runner keeps what it has. On the relay,
  # an address it had not tried is tried now, not in a minute.
  defp act({:link_at, texts}, state) do
    case Enum.take(LinkAt.parse(texts), LinkAt.most()) do
      [] ->
        state

      said ->
        was = candidates(state)
        first = if state.on == :direct and state.up, do: state.link, else: List.first(state.links)
        links = Enum.uniq(Enum.reject([first | said], &is_nil/1))

        if links != state.links do
          LinkAt.keep(links)

          Logger.info(
            "runner: the server's machine link is at #{Enum.map_join(said, ", ", &where/1)}"
          )
        end

        state = %{state | links: links}

        state =
          if state.on == :direct and state.up,
            do: %{state | left: candidates(state) -- [state.link]},
            else: state

        if state.on == :relayed and candidates(state) -- was != [],
          do: %{state | next_trial: now(), trial_left: []},
          else: state
    end
  end

  defp act({:port_ready, id, port, urls}, state) do
    Ports.ready(id, port, urls)
    state
  end

  defp act({:proposed, id, ref, reply}, state) do
    Ports.proposed(id, ref, reply)
    state
  end

  defp act({:port_refused, id, port, why}, state) do
    Ports.refused(id, port, why)
    state
  end

  defp filed(:ok, _what, state), do: state

  defp filed(other, what, state) do
    Logger.warning("runner: could not #{what}: #{inspect(other)}")
    state
  end

  defp gone(:gone, id, state), do: send_term(state, {:gone, id})
  defp gone(_ok, _id, state), do: state

  # --- taking the server's build ---

  defp upgradable?(state),
    do: state.socket == nil and is_binary(state.exe) and is_binary(state.build)

  # The parts are pulled one at a time by a process of its own, which asks
  # this one for the link at each part: a cut ends the pull, and the next
  # offer (at the next hello) resumes it.
  defp take(state, build, sha, size, now) do
    link = self()
    exe = state.exe

    call = fn n ->
      case GenServer.call(link, :peer, 30_000) do
        peer when is_pid(peer) ->
          case Tether.call(peer, {:build_part, sha, n}, 60_000) do
            {:ok, {:ok, bytes}} when is_binary(bytes) -> {:ok, bytes}
            {:ok, {:error, :unknown_build}} -> {:error, :unknown_build}
            {:ok, _other} -> {:ok, :not_a_part}
            {:error, reason} -> {:error, reason}
          end

        _ ->
          {:error, :down}
      end
    end

    Task.start(fn ->
      result =
        LoopyardRunner.Upgrade.take(exe, build, sha, size, call, &send(link, {:taking, sha, &1}))

      send(link, {:taken, sha, result})
    end)

    Logger.info("runner: the server runs build #{build}; taking it over the link")

    %{state | upgrade: %{build: build, sha: sha, size: size, now: now, phase: :taking}}
    |> send_term({:update, %{"state" => "taking", "build" => build, "done" => 0, "size" => size}})
  end

  # A staged build is tried at once when every process here is held by a
  # keeper (so runs on through the stop) and none waits on an answer
  # (`Procs.waits_for/0`); else once those are done, or at once after
  # Update now.
  defp gate(%{upgrade: %{phase: :staged} = upgrade} = state) do
    moves = LoopyardRunner.Pack.under_way()
    running = Procs.waits_for() - moves

    if upgrade.now or running + moves == 0 do
      switch(state)
    else
      send_term(
        %{state | counted: now()},
        {:update,
         %{
           "state" => "waiting",
           "build" => upgrade.build,
           "agents" => running,
           "moves" => moves
         }}
      )
    end
  end

  defp gate(state), do: state

  # Looked at every few seconds while a staged build waits.
  defp idle_yet(%{upgrade: %{phase: :staged}} = state) do
    if now() - state.counted >= 5_000, do: gate(state), else: state
  end

  defp idle_yet(%{replacing: %{phase: :waiting}} = state) do
    if now() - state.counted >= 5_000, do: replace_gate(state), else: state
  end

  defp idle_yet(state), do: state

  defp replace_gate(%{replacing: replacing} = state) do
    unkept = Procs.unkept()
    moves = LoopyardRunner.Pack.under_way()
    asking = Procs.waits_for() - unkept - moves

    if replacing.now or unkept + asking + moves == 0 do
      kept = Procs.running() - unkept

      Logger.warning(
        "runner: stopping so the server starts build #{replacing.build}; " <>
          "#{kept} processes run on through it"
      )

      Process.send_after(self(), :restart, 1_000)

      %{state | replacing: %{replacing | phase: :stopping}}
      |> send_term(
        {:update, %{"state" => "switching", "build" => replacing.build, "kept" => kept}}
      )
    else
      send_term(
        %{state | counted: now()},
        {:update,
         %{
           "state" => "waiting",
           "build" => replacing.build,
           "agents" => unkept,
           "asking" => asking,
           "moves" => moves
         }}
      )
    end
  end

  # The trial is written down, then the runner stops for launchd to start
  # the program at its fixed path, whose launcher tries the new one. A
  # runner started by hand does not stop itself: the trial waits for its
  # next start.
  defp switch(%{upgrade: upgrade} = state) do
    case LoopyardRunner.Upgrade.ready(
           state.exe,
           state.build,
           upgrade.build,
           upgrade.sha,
           state.deadline_s,
           LoopyardRunner.UnderKernel.linked?()
         ) do
      :ok ->
        if state.kept.() do
          Logger.warning(
            "runner: stopping to start build #{upgrade.build}; if it is not acknowledged " <>
              "within #{state.deadline_s} s this build starts again"
          )

          Process.send_after(self(), :restart, 1_000)

          # How many run on through it, held by their keepers.
          kept = Procs.running() - Procs.unkept()

          %{state | upgrade: %{upgrade | phase: :switching}}
          |> send_term(
            {:update, %{"state" => "switching", "build" => upgrade.build, "kept" => kept}}
          )
        else
          Logger.warning(
            "runner: build #{upgrade.build} is ready; it is tried the next time this runner " <>
              "is started"
          )

          %{state | upgrade: %{upgrade | phase: :ready}}
          |> send_term({:update, %{"state" => "ready", "build" => upgrade.build}})
        end

      {:error, reason} ->
        Logger.warning("runner: could not write down the trial: #{inspect(reason)}")
        %{state | upgrade: nil}
    end
  end

  # Where the program stands, said to the server (a refusal, a trial).
  defp report(state),
    do: send_term(state, {:update, LoopyardRunner.Upgrade.report(state.exe, state.build) || %{}})

  # --- frames out ---

  # Over Tether while it is up; dropped while it is down, as below.
  defp send_term(%{peer: peer, up: up} = state, term) when peer != nil do
    with true <- up, {:error, reason} <- Tether.cast(peer, term) do
      Logger.warning("runner: could not send #{elem(term, 0)}: #{inspect(reason)}")
      instead(state, term)
    end

    state
  end

  defp send_term(state, _term), do: state

  # A line the link would not take is replaced by the marker a process uses
  # for one too long to keep, so the gap is said, not silent.
  defp instead(state, {:output, id, seq, _line}) do
    with {:error, reason} <- Tether.cast(state.peer, {:output, id, seq, Proc.too_long()}),
         do: Logger.warning("runner: could not send output: #{inspect(reason)}")
  end

  defp instead(_state, _term), do: :ok

  # The server's build is fetched the way the runner reaches it now: at the
  # relay through the relay, otherwise at the address it was given.
  defp fetch_from(%{on: :relayed, relay: relay}), do: "https://" <> where(relay)
  defp fetch_from(state), do: state.url

  # What the runner says about itself in `hello`. The folders it may start
  # processes in ride along as "roots", so the vocabulary is unchanged and an
  # older mothership simply does not read them.
  #
  # How to start this runner's Loopyard tools for a process rides along the
  # same way, as "mcp": the program and its arguments, to which the
  # mothership adds `--agent <proc>`. A runner that cannot offer them
  # (one used as a library) leaves it out, and its processes get none.
  #
  # "files" is the folder it keeps attached files in (`LoopyardRunner.Files`).
  #
  # "login" is whether it starts at login (`LoopyardRunner.Login.report/2`),
  # read afresh at each hello. A runner that says it can be told to change
  # it (`{:set_login, on}`); one from before it says nothing, and the
  # server does not ask.
  #
  # "link" is the address of the server's machine link it dials directly,
  # and "address" this machine's own on the network it dials over, for the
  # server's page to say how the machine is linked; neither through the
  # relay, where they say nothing true.
  defp facts do
    OS.facts()
    |> put_fact("roots", LoopyardRunner.roots())
    |> put_fact("mcp", LoopyardRunner.mcp())
    |> put_fact("acp", LoopyardRunner.acp())
    |> put_fact("files", Files.dir())
    |> put_fact("services", LoopyardRunner.Abilities.offered())
    # An agent started again has its ports again (`Ports.proc_started/1`).
    |> put_fact("ports_stay", true)
  end

  defp facts(%{on: :direct, link: {host, _port} = link} = state) do
    state.facts
    |> put_fact("link", where(link))
    |> put_fact("address", OS.address_towards(host))
  end

  defp facts(state), do: state.facts

  # One look at a time: told again while fetching, it looks once more after.
  defp catch_up(%{catching_up: {ref, _}} = state), do: %{state | catching_up: {ref, true}}

  defp catch_up(state) do
    link = self()
    ref = make_ref()
    catch_up = Keyword.get(state.opts, :catch_up, &LoopyardRunner.Tools.catch_up/0)

    Task.start(fn ->
      try do
        catch_up.()
      after
        send(link, {:caught_up, ref})
      end
    end)

    %{state | catching_up: {ref, false}}
  end

  # What it has of each coding agent, read again at every hello: versions
  # fetched, or marked bad, since the runner started.
  defp tools(facts) do
    case LoopyardRunner.acp() do
      %{} = acp -> Map.put(facts, "acp", acp)
      nil -> facts
    end
  end

  # Whether it starts at login, read from launchd at every hello, so a
  # change made on this Mac (`runner uninstall`) is true on the page the
  # next time it links. The runner the server starts says nothing: the
  # server says it for its own machine.
  defp login(facts, %{socket: nil} = state),
    do: Map.put(facts, "login", LoopyardRunner.Login.report(:runner, state.login))

  defp login(facts, _state), do: facts

  # Its build, said by every runner from a packed program; and for one that
  # can take the server's, which program it runs and where that stands.
  defp program(facts, state) do
    facts = put_fact(facts, "build", state.build)
    # The runner the server starts here stops for a new program when told
    # (`{:restart, build, how}`).
    facts = if state.socket, do: Map.put(facts, "restarts", true), else: facts

    if upgradable?(state) do
      facts
      |> put_fact("program", LoopyardRunner.Upgrade.program())
      |> put_fact("update", LoopyardRunner.Upgrade.report(state.exe, state.build))
    else
      facts
    end
  end

  defp put_fact(facts, _key, nil), do: facts
  defp put_fact(facts, key, value), do: Map.put(facts, key, value)

  defp now, do: System.monotonic_time(:millisecond)

  @again_ms 5_000

  defp promote(%{build: build} = state) do
    if upgradable?(state) and LoopyardRunner.Upgrade.on_trial?(state.exe, build) do
      if LoopyardRunner.Upgrade.waits_for(state.exe) do
        Process.send_after(self(), :promote, @again_ms)
        state
      else
        promoted(state)
      end
    else
      state
    end
  end

  defp promoted(%{build: build} = state) do
    case LoopyardRunner.Upgrade.promote(state.exe) do
      :ok ->
        Logger.info(
          "runner: the server acknowledged build #{build}; it is this machine's program now " <>
            "(the one before is kept as #{LoopyardRunner.Upgrade.previous(state.exe)})"
        )

        # Only now: what this machine would have gone back to until here
        # was not touched.
        exe = state.exe
        Task.start(fn -> LoopyardRunner.Programs.clean(exe) end)

        send_term(state, {:update, %{}})

      {:error, text} ->
        Logger.warning("runner: build #{build} was acknowledged, but #{text}")
        state
    end
  end
end
