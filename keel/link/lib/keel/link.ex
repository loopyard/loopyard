defmodule Keel.Link do
  @moduledoc """
  A node's link to its mothership (`Keel.Contract`): a layer like any
  other, on the boot layer (`Keel.Stack`), started by a host's own link
  layer.

  It says what the node is and runs, is told which stack to run, fetches
  the layers that are not here and hands them over, and passes on what the
  mothership says of them (good, now, ask again) and what the boot layer
  does (each step). It decides nothing about what runs.

      dial ──up──> hello(about, running, state)
        │            ├─ keep
        │            └─ run S ── Keel.Stack.consider ── {:fetch, layers}
        │                 └─ parts ─> check ─> Keel.Stack.take ─> again
        │
        └─ refused by the mothership's authenticate (not known there):
           said once, the link let go and dialed again only every
           `unknown_ms:`; dialing as usual again the moment one is let in

  ## The ways

  `ways:` is asked before every dial, so a host may change its mind: `fn
  link -> [{name, tether_options} | {name, tether_options, way_options}]`,
  best first. A name is what the log calls it and says which way it is: the
  same address must keep its name when the order changes. Way options:

    * `within_ms:` how long it has to come up before the next is tried
      (default `switch_ms:`)
    * `fallback: true`: used only while no other answers. Linked through
      one, the others are dialed beside it every `return_ms:`, each for its
      time, and the first to come up becomes the link; the fallback is
      left only then, so there is no gap

  A link that drops is dialed again where it was for that way's time, then
  every other way in turn, each once, and round again.

  ## Options

    * `protocol:` (required) the Tether protocol name both ends use
    * `ways:` above. The host's TLS options, its key and how it holds the
      mothership to its own go there; Keel adds the protocol, its versions,
      its handler, the hello and the frame bound. An empty list: nothing is
      dialed until there is one
    * `stack:` the boot layer's process (`Keel.Stack`)
    * `switch_ms:` how long a way has to come up (15 s)
    * `return_ms:` how often better ways are tried from a fallback (60 s)
    * `again_ms:` how long until a hello not answered, a fetch cut off or
      a refusal is asked again (30 s)
    * `unknown_ms:` how long a node the mothership does not know waits
      between dials (five minutes). A dial its `authenticate:` refused
      (Tether's `{:refused, :not_allowed}`) is the mothership saying who
      this node is not, which dialing again every few seconds does not
      change; a dial that fails on the way is not that
    * `not_known:` `fn unknown_ms -> text`, what the log says, once, then
    * `log:` the word its log lines start with (`"keel"`)
    * `peer:` what they call the mothership (`"the mothership"`)
    * `name:` the process name (`Keel.Link`)
  """

  use GenServer

  alias Keel.{Contract, Stack, Store, Transfer}

  @switch_ms 15_000
  @return_ms 60_000
  @again_ms 30_000
  @hello_ms 15_000
  @part_ms 30_000
  @unknown_ms 5 * 60_000

  def start_link(opts),
    do: GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))

  def child_spec(opts),
    do: %{id: Keyword.get(opts, :name, __MODULE__), start: {__MODULE__, :start_link, [opts]}}

  @doc "Where it stands, for a look from outside."
  def info(link \\ __MODULE__), do: GenServer.call(link, :info)

  @doc """
  For a host's key check that turned the other end of `way` away (its pin
  did not hold): said once in the log until the link is next up.
  """
  def not_the_mothership(link, way), do: send(link, {:not_the_mothership, way})

  @doc """
  How the link stands, without asking the process: `%{"up", "way", "why",
  "at"}`, `why` saying what each way tried answered while it is not up; nil
  when there is no link here.
  """
  def standing, do: :persistent_term.get({__MODULE__, :standing}, nil)

  @impl true
  def init(opts) do
    # So `terminate/2` runs, and nothing says this link is up after it.
    Process.flag(:trap_exit, true)
    Code.ensure_loaded!(Keel.Link.Handler)
    peer_name = Keyword.get(opts, :peer, "the mothership")

    s = %{
      stack: Keyword.get(opts, :stack, Stack),
      protocol: Keyword.fetch!(opts, :protocol),
      ways: Keyword.get(opts, :ways, fn _ -> [] end),
      log: Keyword.get(opts, :log, "keel"),
      peer_name: peer_name,
      switch_ms: Keyword.get(opts, :switch_ms, @switch_ms),
      return_ms: Keyword.get(opts, :return_ms, @return_ms),
      again_ms: Keyword.get(opts, :again_ms, @again_ms),
      unknown_ms: Keyword.get(opts, :unknown_ms, @unknown_ms),
      not_known: Keyword.get(opts, :not_known, &not_known_words(peer_name, &1)),
      # Not known to the mothership: false; `:waiting` while the link is
      # let go until the next ask; `:asking` while that dial is out.
      unknown: false,
      fetching: nil,
      # The processes working for it (`at_work/2`).
      at_work: [],
      later: false,
      peer: nil,
      watch: nil,
      up: false,
      way: nil,
      # The ways dialed in vain since the link was last up or a hello answered.
      tried: [],
      since: now(),
      # A better way being dialed beside a fallback: `{peer, watch, way,
      # since}`, and the ways still to try after it.
      beside: nil,
      beside_left: [],
      beside_at: now(),
      # Whether the mothership has taken this link's hello, and the steps
      # to tell it once it has.
      heard: false,
      untold: [],
      said: MapSet.new(),
      # What each way last tried answered, in words.
      answers: %{}
    }

    Stack.subscribe(s.stack)
    send(self(), :dial)
    Process.send_after(self(), :tick, 1_000)
    {:ok, stand(s)}
  end

  @impl true
  def handle_call(:info, _from, s),
    do: {:reply, Map.take(s, [:up, :way, :fetching, :unknown, :tried]), s}

  @impl true
  def handle_info(:dial, s), do: {:noreply, dial(s, nil)}

  # The wait of a node the mothership did not know is over: it asks again,
  # the way it was refused on.
  def handle_info({:knock, way}, %{unknown: :waiting, peer: nil} = s),
    do: {:noreply, dial(%{s | unknown: :asking}, way)}

  def handle_info({:knock, _way}, s), do: {:noreply, s}

  def handle_info({:tether, ref, :up}, %{watch: ref} = s), do: {:noreply, linked(s)}

  def handle_info({:tether, ref, _down}, %{watch: ref} = s) do
    # A link that was up and drops starts afresh: the ways tried in vain
    # before it came up have had time to answer again since.
    {since, tried} = if s.up, do: {now(), []}, else: {s.since, s.tried}
    {:noreply, stand(%{s | up: false, heard: false, since: since, tried: tried})}
  end

  # A better way answers: it is the link from now.
  def handle_info({:tether, ref, :up}, %{beside: {peer, ref, way, _}} = s) do
    info(s, "#{text(way)} answers again; leaving #{text(s.way)}")
    s = stop(%{s | beside: nil, beside_left: []})
    {:noreply, linked(%{s | peer: peer, watch: ref, way: way})}
  end

  def handle_info({:tether, _ref, _}, s), do: {:noreply, s}

  def handle_info({:EXIT, pid, _reason}, s),
    do: {:noreply, %{s | at_work: List.delete(s.at_work, pid)}}

  def handle_info(:tick, s) do
    Process.send_after(self(), :tick, 1_000)
    {:noreply, s |> first_way() |> not_known() |> next_way() |> better_way()}
  end

  def handle_info({:not_the_mothership, way}, s) do
    s = answered_by(s, way, "what answered is not #{s.peer_name}")

    {:noreply,
     say(
       s,
       "what answered at #{text(way)} is not #{s.peer_name}: its key is not the one held here"
     )}
  end

  def handle_info(:ask_again, s), do: {:noreply, hello(s)}

  def handle_info({:answer, peer, state, reply}, %{peer: peer} = s),
    do: {:noreply, answered(s, state, reply)}

  def handle_info({:answer, _old, _state, _reply}, s), do: {:noreply, s}

  def handle_info({:fetched, id, offer, result}, %{fetching: id} = s) do
    s = %{s | fetching: nil}

    case result do
      :ok ->
        {:noreply, consider(s, offer, :run)}

      {:bad, why} ->
        Stack.refuse(s.stack, id, why)
        {:noreply, s}

      {:cut, why} ->
        warn(s, "fetching #{offer["name"]} stopped: #{why}; it goes on from there")
        Process.send_after(self(), :ask_again, s.again_ms)
        {:noreply, s}
    end
  end

  def handle_info({:fetched, _, _, _}, s), do: {:noreply, s}

  # What was offered while a stack was on trial is asked for again after it.
  def handle_info({Stack, event}, %{later: true} = s)
      when elem(event, 0) in [:good, :rolled_back] do
    send(self(), :ask_again)
    {:noreply, tell(%{s | later: false}, event)}
  end

  # What the boot layer does, for the mothership to know.
  def handle_info({Stack, event}, s), do: {:noreply, tell(s, event)}

  # What the mothership says of a stack, for the boot layer to act on.
  def handle_info({:good, id}, s) do
    Stack.good(s.stack, id)
    {:noreply, s}
  end

  def handle_info({:now, id}, s) do
    Stack.now(s.stack, id)
    {:noreply, s}
  end

  def handle_info(_, s), do: {:noreply, s}

  @impl true
  def terminate(_reason, s) do
    for pid <- s.at_work, ref = Process.monitor(pid) do
      Process.exit(pid, :kill)
      receive do: ({:DOWN, ^ref, _, _, _} -> :ok)
    end

    # The connection may be gone already, when the VM or the layer stops.
    try do
      stop(s)
    catch
      _, _ -> :ok
    end

    :persistent_term.erase({__MODULE__, :standing})
  end

  # --- the conversation ---

  defp linked(s) do
    info(s, "linked to #{s.peer_name} (#{text(s.way)})")

    s = %{s | up: true, heard: false, unknown: false, said: MapSet.new(), answers: %{}}
    hello(stand(%{s | beside_at: now()}))
  end

  defp hello(%{up: false} = s), do: s

  defp hello(s) do
    link = self()
    %{peer: peer, stack: stack} = s

    at_work(s, fn ->
      # The boot layer may be busy switching: asked here, not in the link.
      %{about: about, running: running, state: state} = Stack.info(stack)
      message = {:hello, about, running, state}
      send(link, {:answer, peer, state, Tether.call(peer, message, @hello_ms)})
    end)
  end

  # Beside the link, for what takes a while, and never longer than it: the
  # link after this one writes to the same files.
  defp at_work(s, fun) do
    {:ok, pid} = Task.start_link(fun)
    %{s | at_work: [pid | s.at_work]}
  end

  defp answered(s, state, {:ok, :keep}), do: taken(s, state)

  defp answered(s, state, {:ok, {how, offer}}) when how in [:run, :retry] do
    s = taken(s, state)

    if Contract.offer?(offer),
      do: consider(s, offer, how),
      else: say(s, "#{s.peer_name} offered something this node cannot read")
  end

  # Nothing this way: the next one, if there is one not asked since the
  # last that answered; else it stays, and asks again.
  defp answered(s, _state, {:ok, {:refused, reason}}) do
    reason = if Contract.refusal?(reason), do: reason, else: "no reason it could read"
    s = answered_by(s, s.way, reason)
    s = say(s, "#{s.peer_name} serves this node nothing this way: #{reason}")
    tried = Enum.uniq([s.way | s.tried])

    case Enum.find(ways(s), fn {name, _, _} -> name not in tried end) do
      {name, _, _} ->
        dial(%{s | tried: tried}, name)

      nil ->
        Process.send_after(self(), :ask_again, s.again_ms)
        %{s | tried: [s.way]}
    end
  end

  defp answered(%{up: true} = s, _state, _other) do
    warn(s, "hello not answered")
    Process.send_after(self(), :ask_again, s.again_ms)
    s
  end

  defp answered(s, _state, _other), do: s

  # The mothership took the hello: this way works, and it now knows what
  # happened here before it could be told.
  defp taken(s, state) do
    if match?({:rolled_back, _, _}, state), do: Stack.reported(s.stack)
    for event <- Enum.reverse(s.untold), do: Tether.cast(s.peer, {:progress, event})

    with %{numbers: text} when is_binary(text) <- safe_info(s),
         do: Tether.cast(s.peer, {:progress, {:state, text}})

    %{s | heard: true, untold: [], tried: []}
  end

  defp safe_info(s) do
    Stack.info(s.stack)
  catch
    :exit, _ -> nil
  end

  defp tell(%{heard: true, up: true} = s, event) do
    Tether.cast(s.peer, {:progress, event})
    s
  end

  defp tell(s, event), do: %{s | untold: Enum.take([event | s.untold], 20)}

  # --- fetching ---

  defp consider(s, %{"hash" => id} = offer, how) do
    if s.fetching == id do
      s
    else
      case Stack.consider(s.stack, offer, how) do
        {:fetch, hashes} -> fetch(s, offer, hashes)
        :later -> %{s | later: true}
        :nothing -> s
      end
    end
  catch
    # Busy switching, or gone: asked again.
    :exit, _ ->
      Process.send_after(self(), :ask_again, s.again_ms)
      s
  end

  defp fetch(s, %{"hash" => id} = offer, hashes) do
    layers = Enum.filter(offer["layers"], &(&1["hash"] in hashes))
    size = layers |> Enum.map(& &1["size"]) |> Enum.sum()
    of = layers |> Enum.map(& &1["parts"]) |> Enum.sum()
    info(s, "getting #{offer["name"]} (#{Keel.short(id)}), #{size} bytes")

    link = self()
    %{peer: peer, stack: stack} = s

    at_work(%{s | fetching: id}, fn ->
      store = Stack.info(stack).store
      Store.mkdir_private!(Path.join(store, "downloads"))

      told = fn before, {have, _} ->
        Tether.cast(peer, {:progress, {:fetching, id, before + have, of}})
      end

      result =
        try do
          layers
          |> Enum.reduce_while(0, fn layer, before ->
            case layer(stack, store, peer, layer, &told.(before, &1)) do
              :ok -> {:cont, before + layer["parts"]}
              error -> {:halt, error}
            end
          end)
          |> case do
            n when is_integer(n) ->
              Tether.cast(peer, {:progress, {:verifying, id}})
              :ok

            error ->
              error
          end
        rescue
          e -> {:cut, "fetching raised #{inspect(e.__struct__)}"}
        catch
          kind, _ -> {:cut, "fetching failed (#{kind})"}
        end

      send(link, {:fetched, id, offer, result})
    end)
  end

  defp layer(stack, store, peer, %{"hash" => hash, "size" => size}, told) do
    file = Store.download(store, hash)

    ask = fn n ->
      case Tether.call(peer, {:part, hash, n}, @part_ms) do
        {:ok, {:part, ^n, bin}} when is_binary(bin) -> {:ok, bin}
        {:ok, {:part, _, _}} -> {:ok, :not_the_part}
        {:ok, :no_such_part} -> {:error, :gone}
        {:ok, _} -> {:ok, :not_a_part}
        {:error, reason} -> {:error, reason}
      end
    end

    case Transfer.take(ask, size, file, resume: true, told: told) do
      :ok ->
        taken = Stack.take(stack, store, hash, file)
        File.rm(file)
        with {:error, text} <- taken, do: {:bad, text}

      {:error, :bad, text} ->
        File.rm(file)
        {:bad, text}

      {:error, _kind, text} ->
        {:cut, text}
    end
  end

  # --- the ways ---

  # `{name, tether options, way options}`, best first.
  defp ways(s) do
    for way <- s.ways.(self()) do
      case way do
        {name, opts} -> {name, opts, []}
        {name, opts, more} -> {name, opts, more}
      end
    end
  rescue
    _ -> []
  end

  defp within(s, name) do
    case List.keyfind(ways(s), name, 0) do
      {_, _, more} -> Keyword.get(more, :within_ms, s.switch_ms)
      nil -> 0
    end
  end

  defp fallback?({_, _, more}), do: more[:fallback] == true

  defp dial(s, name) do
    s = stop(s)
    ways = ways(s)

    case if(name, do: List.keyfind(ways, name, 0), else: List.first(ways)) do
      nil ->
        %{s | since: now()}

      {name, opts, _} ->
        s = %{s | way: name, since: now()}

        case connect(s, opts) do
          {:ok, peer} ->
            stand(%{s | peer: peer, watch: Tether.watch(peer)})

          {:error, what} ->
            say(s, "could not dial #{s.peer_name} (#{text(name)}): #{what}")
        end
    end
  end

  # A host's key goes into `socket:`, so nothing here may crash with its
  # options in a report: a bad option once printed a key's bytes. A
  # failure is said by its kind alone.
  defp connect(s, opts) do
    Tether.connect(
      opts ++
        [
          protocol: s.protocol,
          versions: Contract.versions(),
          handler: Keel.Link.Handler,
          hello: %{},
          assigns: %{link: self()},
          max_frame_bytes: Contract.max_frame_bytes()
        ]
    )
  rescue
    e -> {:error, inspect(e.__struct__)}
  catch
    kind, _ -> {:error, inspect(kind)}
  end

  defp stop(s) do
    s = let_go_beside(s)
    if s.peer, do: let_go(s.peer, s.watch)
    %{s | peer: nil, watch: nil, up: false, heard: false}
  end

  defp let_go(peer, watch) do
    Tether.unwatch(watch)
    Process.unlink(peer)
    Process.exit(peer, :shutdown)
  end

  defp let_go_beside(%{beside: {peer, watch, _, _}} = s) do
    let_go(peer, watch)
    %{s | beside: nil}
  end

  defp let_go_beside(s), do: s

  # The host gave no way yet (its node is not one of the mothership's
  # yet): nothing is waited for until it does, and then it is dialed at
  # once.
  defp first_way(%{peer: nil, way: nil} = s) do
    if ways(s) == [], do: %{s | since: now()}, else: dial(s, nil)
  end

  defp first_way(s), do: s

  # Refused by the mothership's authenticate: it does not know this node.
  # Tether keeps a dial's failure in `dial_error` until one succeeds, and
  # tells this refusal from a dial that failed on the way. Only the first
  # is waited out: said once, the link let go, and asked again after
  # `unknown_ms`, on the same way.
  defp not_known(%{peer: peer, up: false} = s) when peer != nil do
    case Tether.info(peer) do
      {:ok, %{dial_error: {:refused, :not_allowed}}} ->
        if s.unknown == false, do: warn(s, safely_said(s))
        Process.send_after(self(), {:knock, s.way}, s.unknown_ms)
        s = answered_by(s, s.way, "it does not know this node's key")
        stand(%{stop(s) | unknown: :waiting, since: now()})

      _ ->
        s
    end
  end

  # A host that takes its ways away meanwhile (its node being made one of
  # the mothership's again) is dialed as soon as it gives one, as at first
  # (`first_way/1`), not when the wait is over.
  defp not_known(%{unknown: :waiting, peer: nil} = s) do
    if ways(s) == [], do: %{s | unknown: :asking, way: nil}, else: s
  end

  defp not_known(s), do: s

  defp safely_said(s) do
    case s.not_known.(s.unknown_ms) do
      text when is_binary(text) -> text
      _ -> not_known_words(s.peer_name, s.unknown_ms)
    end
  rescue
    _ -> not_known_words(s.peer_name, s.unknown_ms)
  end

  defp not_known_words(peer, ms),
    do: "#{peer} does not know this node, so it is not let in; asking again every #{every(ms)}"

  defp every(ms) when ms >= 60_000 and rem(ms, 60_000) == 0,
    do: if(ms == 60_000, do: "minute", else: "#{div(ms, 60_000)} minutes")

  defp every(ms) when ms >= 1_000, do: "#{div(ms, 1_000)} s"
  defp every(ms), do: "#{ms} ms"

  # Not up on one way for its time: the best one not tried since one last
  # answered; when all were, round again. Not while it waits to ask again
  # as one not known.
  defp next_way(%{unknown: :waiting} = s), do: s
  defp next_way(%{up: true} = s), do: s
  defp next_way(%{way: nil} = s), do: s

  defp next_way(s) do
    if now() - s.since >= within(s, s.way) do
      s = answered_by(s, s.way, "no answer")

      case ways(s) do
        [] ->
          say(%{s | since: now()}, "there is no way to #{s.peer_name}")

        # The only one: Tether goes on dialing it.
        [{name, _, _}] when name == s.way and s.peer != nil ->
          s |> Map.put(:since, now()) |> waiting() |> stand()

        ways ->
          tried = Enum.uniq([s.way | s.tried])

          case Enum.find(ways, fn {name, _, _} -> name not in tried end) do
            {name, _, _} -> dial(%{s | tried: tried}, name)
            nil -> dial(waiting(%{s | tried: []}), nil)
          end
      end
    else
      s
    end
  end

  defp waiting(s) do
    say(
      s,
      "waiting to hear from #{s.peer_name}; running #{Keel.short(Keel.running())} meanwhile"
    )
  end

  # Linked through a fallback: the better ways are dialed beside it, one
  # after another, and the link moves only when one is up. Not while a
  # fetch goes on over it.
  defp better_way(%{up: true, fetching: nil, beside: nil} = s) do
    ways = ways(s)
    current = List.keyfind(ways, s.way, 0)

    cond do
      s.beside_left != [] ->
        [name | left] = s.beside_left
        s = %{s | beside_left: left}

        with {name, opts, _} <- List.keyfind(ways, name, 0),
             {:ok, peer} <- connect(s, opts) do
          %{s | beside: {peer, Tether.watch(peer), name, now()}}
        else
          _ -> s
        end

      current != nil and fallback?(current) and now() - s.beside_at >= s.return_ms ->
        better = for way <- ways, not fallback?(way), do: elem(way, 0)
        %{s | beside_left: better, beside_at: now()}

      true ->
        s
    end
  end

  defp better_way(%{beside: {_, _, name, since}} = s) do
    if not s.up or now() - since >= within(s, name),
      do: %{let_go_beside(s) | beside_at: now()},
      else: s
  end

  defp better_way(s), do: s

  # --- saying it ---

  defp answered_by(s, way, words),
    do: stand(%{s | answers: Map.put_new(s.answers, way, words)})

  defp stand(s) do
    why =
      if not s.up and s.answers != %{} do
        s.answers
        |> Enum.map_join("; ", fn {way, words} -> "#{text(way)}: #{words}" end)
        |> String.slice(0, 500)
      end

    standing = %{"up" => s.up, "way" => s.way && text(s.way), "why" => why}

    if Map.drop(standing() || %{}, ["at"]) != standing,
      do:
        :persistent_term.put(
          {__MODULE__, :standing},
          Map.put(standing, "at", System.os_time(:second))
        )

    s
  end

  # Said once until the link is next up.
  defp say(s, text) do
    if MapSet.member?(s.said, text) do
      s
    else
      warn(s, text)
      %{s | said: MapSet.put(s.said, text)}
    end
  end

  defp text(way) when is_binary(way), do: way
  defp text(way), do: inspect(way) |> String.trim_leading(":")

  defp info(s, text), do: :logger.log(:info, "~ts", ["#{s.log}: #{text}"])
  defp warn(s, text), do: :logger.log(:warning, "~ts", ["#{s.log}: #{text}"])

  defp now, do: System.monotonic_time(:millisecond)
end

defmodule Keel.Link.Handler do
  @moduledoc false
  # What a mothership may say to a node (`Keel.Contract`). Anything else
  # is not understood, and dropped.
  @behaviour Tether.Handler
  import Keel.Contract, only: [hash: 1]

  @impl true
  def handle_cast({kind, id}, peer) when kind in [:good, :now] and hash(id) do
    if Keel.hash?(id), do: send(peer.assigns.link, {kind, id})
  end

  def handle_cast(:ask_again, peer), do: send(peer.assigns.link, :ask_again)
end
