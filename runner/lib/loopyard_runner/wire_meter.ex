defmodule LoopyardRunner.WireMeter do
  @moduledoc """
  What this end sees of its Tether links, for the machine page's Wire
  section (`Loopyard.WireWatch`): the same module at both ends, the server
  measuring its side and the runner reporting its own (`report/0`, in its
  vitals report).

  Nothing here sends anything. It counts what already happens:

    * **Messages handled**, per link, from Tether's `[:tether, :handler,
      :stop]` events: one counter bump per message this side handled.
    * **Streams by kind**, from `[:tether, :stream, :open | :close]`: how
      many of each kind are open (the kind is the tag of the term a stream
      was opened with, so a new kind is counted with no change here), and
      the bytes of those that ended.
    * **Every open stream, one by one** (`streams/1`), from
      `Tether.streams/1`: what it was opened with (so its kind and what it
      is for), its bytes each way, and how long a send on it has waited
      for the other side's credit (`credit_wait_ms`). Tether keeps these in
      the connection, so no pump counts anything: a stream of any kind is
      shown with no change here.
    * **A client's own heartbeat figures**, from `[:tether, :connection,
      :stats]` (every 15 s, Tether's own ping, its round trip included) and
      `[:tether, :connection, :up]`: for the kernel link, which the runner
      under a kernel has no handle on but shares a VM with.

  Kept in a public ETS table owned by this process.
  """
  use GenServer

  @counts :loopyard_wire_counts
  @handler "loopyard-wire-meter"
  # The most streams a report carries.
  @report_streams 32

  def start_link(_opts \\ []), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  # --- streams, as Tether keeps them ---

  @doc false
  # Pumps counted their streams by hand before `Tether.streams/1` (and a
  # bundle from then may still call these): they do nothing now.
  def track(_stream, _open), do: :ok
  @doc false
  def untrack(_stream), do: :ok
  @doc false
  def counted(_stream, _way, _n), do: :ok
  @doc false
  def sending(_stream, _on?), do: :ok

  @doc """
  The streams open on the connection `peer` (a Tether peer's pid), from
  `Tether.streams/1`, oldest first, each `%{id:, kind:, about:, side:,
  opened_at:, age_ms:, in:, out:, waiting_ms:}`: `waiting_ms` how long a
  send on it has waited for the other side's credit, 0 when none waits.
  nil when the connection cannot say (gone, or too busy to answer).
  """
  def streams(peer) do
    case safe_streams(peer) do
      {:ok, streams} ->
        at = now()

        streams
        |> Enum.map(fn s ->
          %{
            id: s.id,
            kind: if(s.open == nil, do: kind(s.name), else: kind(s.open)),
            about: about(s.open),
            side: s.side,
            opened_at: at - s.open_ms,
            age_ms: s.open_ms,
            in: s.bytes_in,
            out: s.bytes_out,
            waiting_ms: s.credit_wait_ms || 0
          }
        end)
        |> Enum.sort_by(&{&1.opened_at, &1.id})

      _ ->
        nil
    end
  end

  defp safe_streams(peer) do
    Tether.streams(peer)
  catch
    :exit, _ -> {:error, :disconnected}
  end

  # --- what Tether says ---

  @doc """
  Streams of each kind open now on `role`'s connections of protocol `name`
  with id `id`, and the bytes of those of each kind that ended:
  `%{kind => %{open:, closed:, in:, out:}}`.
  """
  def kinds(role, name, id) do
    open = for {{:open, ^role, ^name, ^id, kind}, n} <- all(), into: %{}, do: {kind, n}

    closed =
      for {{:closed, ^role, ^name, ^id, kind}, n, i, o} <- all(),
          into: %{},
          do: {kind, {n, i, o}}

    for kind <- Enum.uniq(Map.keys(open) ++ Map.keys(closed)), into: %{} do
      {n, i, o} = Map.get(closed, kind, {0, 0, 0})
      {kind, %{open: max(Map.get(open, kind, 0), 0), closed: n, in: i, out: o}}
    end
  end

  @doc "Messages this side has handled from `role`'s connections of `name` with id `id`."
  def messages(role, name, id), do: count({:messages, role, name, id})

  @doc """
  The last heartbeat figures of this side's client of protocol `name`
  (`Tether.info/1`'s numbers, as `[:tether, :connection, :stats]` gives
  them) with when they came, and how many times it came up: `%{stats:,
  at:, ups:}`, nil before any.
  """
  def client(name) do
    case :ets.lookup(@counts, {:stats, :client, name}) do
      [{_, stats, at}] -> %{stats: stats, at: at, ups: count({:ups, :client, name})}
      [] -> nil
    end
  rescue
    ArgumentError -> nil
  end

  @doc "Forget the counts of connections with id `id` (a machine removed)."
  def forget(id) do
    for {key, _} <- all(),
        is_tuple(key),
        tuple_size(key) >= 4,
        elem(key, 3) == id,
        do: :ets.delete(@counts, key)

    for {key, _, _, _} <- all(), elem(key, 3) == id, do: :ets.delete(@counts, key)
    :ok
  rescue
    ArgumentError -> :ok
  end

  defp count(key) do
    case :ets.lookup(@counts, key) do
      [{_, n}] -> n
      [] -> 0
    end
  rescue
    ArgumentError -> 0
  end

  defp all do
    :ets.tab2list(@counts)
  rescue
    ArgumentError -> []
  end

  @doc """
  What this runner says of its links, in its vitals report: plain data,
  string keys, small. `peer` is the machine link's connection now (nil
  while it has none).

      %{"machine" => %{"rtt_ms" => 12, "bytes_in" => ..., "bytes_out" => ...,
                       "up_ms" => ..., "quiet_ms" => ..., "messages" => n,
                       "unacknowledged" => n, "window" => n, "send_queue" => bytes},
        "kernel" => %{"rtt_ms" => ..., "bytes_in" => ..., "messages" => n, "at" => s, ...},
        "streams" => [%{"id" => 3, "kind" => "port", "about" => ["agent.1", 3000],
                        "age_ms" => ..., "in" => ..., "out" => ..., "waiting_ms" => 0}]}

  The machine's and the kernel's figures carry `"answered_ms"` (since a
  ping was last answered) and `"unanswered_pings"`; a runner from before
  `Tether.streams/1` sent neither, and only the streams its pumps counted.
  """
  def report(peer) do
    machine = Loopyard.Wire.Shapes.protocol()
    kernel = LoopyardKernel.protocol()

    machine_figures =
      case peer && safe_info(peer) do
        {:ok, info} -> figures(info)
        _ -> nil
      end

    kernel_figures =
      case client(kernel) do
        %{stats: stats, at: at} ->
          stats
          |> figures()
          |> Map.put("at", div(at, 1000))

        nil ->
          nil
      end

    streams =
      if is_pid(peer) do
        (streams(peer) || [])
        |> Enum.take(@report_streams)
        |> Enum.map(fn s ->
          %{
            "id" => s.id,
            "kind" => s.kind,
            "about" => s.about,
            "age_ms" => s.age_ms,
            "in" => s.in,
            "out" => s.out,
            "waiting_ms" => s.waiting_ms
          }
        end)
      else
        []
      end

    %{
      "machine" =>
        machine_figures &&
          Map.put(machine_figures, "messages", messages_of(:client, machine)),
      "kernel" =>
        kernel_figures && Map.put(kernel_figures, "messages", messages_of(:client, kernel)),
      "streams" => streams
    }
    |> Map.reject(fn {_k, v} -> v == nil end)
  end

  defp messages_of(role, name),
    do: for({{:messages, ^role, ^name, _id}, n} <- all(), reduce: 0, do: (sum -> sum + n))

  defp safe_info(peer) do
    Tether.info(peer)
  catch
    :exit, _ -> {:error, :disconnected}
  end

  @figures ~w(rtt_ms answered_ms unanswered_pings bytes_in bytes_out up_ms quiet_ms unacknowledged unhandled send_queue pending)a

  defp figures(info) do
    base =
      for key <- @figures, is_integer(info[key]), into: %{}, do: {Atom.to_string(key), info[key]}

    case info[:cast_window] do
      %{casts: casts} when is_integer(casts) -> Map.put(base, "window", casts)
      _ -> base
    end
  end

  @doc """
  The kind of a stream from the term it was opened with: its tag (`:port`
  of `{:port, proc, port}`), as a string; "other" for a term without one.
  """
  def kind(open) when is_tuple(open) and tuple_size(open) > 0 and is_atom(elem(open, 0)),
    do: Atom.to_string(elem(open, 0))

  def kind(open) when is_atom(open) and open not in [nil, true, false], do: Atom.to_string(open)
  def kind(_open), do: "other"

  @doc """
  What a stream is for, from the rest of its term: its strings (cut to 80)
  and integers, at most four, in order. Anything else (a map, a key) is
  left out, so nothing secret a term might carry is kept or shown.
  """
  def about(open) when is_tuple(open) and tuple_size(open) > 1 do
    open
    |> Tuple.to_list()
    |> tl()
    |> Enum.flat_map(fn
      s when is_binary(s) -> if String.valid?(s), do: [String.slice(s, 0, 80)], else: []
      n when is_integer(n) -> [n]
      _ -> []
    end)
    |> Enum.take(4)
  end

  def about(_open), do: []

  # --- the tables' owner ---

  @doc false
  # Its state's shape, for new code taken by a server as it runs
  # (`Loopyard.StateVersion`): raised when it changes.
  def __state_version__, do: %{version: 1, keys: :any}

  @impl true
  def init(nil) do
    if :ets.whereis(@counts) == :undefined,
      do: :ets.new(@counts, [:named_table, :set, :public, write_concurrency: true])

    :telemetry.detach(@handler)

    :ok =
      :telemetry.attach_many(
        @handler,
        [
          [:tether, :handler, :stop],
          [:tether, :stream, :open],
          [:tether, :stream, :close],
          [:tether, :connection, :stats],
          [:tether, :connection, :up]
        ],
        &__MODULE__.handle_event/4,
        nil
      )

    {:ok, nil}
  end

  @impl true
  def handle_info(_other, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, _state), do: :telemetry.detach(@handler)

  @doc false
  # In whichever process Tether emits it: kept to an ETS write or two.
  def handle_event([:tether, :handler, :stop], _m, %{role: role, name: name} = meta, _) do
    bump({:messages, role, name, key_id(meta)}, 1)
  end

  def handle_event([:tether, :stream, :open], _m, %{role: role, name: name, open: open} = meta, _) do
    bump({:open, role, name, key_id(meta), kind(open)}, 1)
  end

  def handle_event([:tether, :stream, :close], m, %{role: role, name: name, open: open} = meta, _) do
    id = key_id(meta)
    kind = kind(open)
    bump({:open, role, name, id, kind}, -1)

    _ =
      :ets.update_counter(
        @counts,
        {:closed, role, name, id, kind},
        [{2, 1}, {3, m[:bytes_in] || 0}, {4, m[:bytes_out] || 0}],
        {{:closed, role, name, id, kind}, 0, 0, 0}
      )

    :ok
  rescue
    ArgumentError -> :ok
  end

  def handle_event([:tether, :connection, :stats], m, %{role: :client, name: name}, _) do
    :ets.insert(@counts, {{:stats, :client, name}, m, System.system_time(:millisecond)})
    :ok
  rescue
    ArgumentError -> :ok
  end

  def handle_event([:tether, :connection, :up], _m, %{role: :client, name: name}, _),
    do: bump({:ups, :client, name}, 1)

  def handle_event(_event, _m, _meta, _config), do: :ok

  # A client's id is its own name for itself, which can change; its links
  # are told apart by protocol alone.
  defp key_id(%{role: :client}), do: nil
  defp key_id(meta), do: meta[:id]

  defp bump(key, n) do
    _ = :ets.update_counter(@counts, key, {2, n}, {key, 0})
    :ok
  rescue
    ArgumentError -> :ok
  end

  defp now, do: System.system_time(:millisecond)
end
