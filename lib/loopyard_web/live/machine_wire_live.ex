defmodule LoopyardWeb.MachineWireLive do
  @moduledoc """
  The wire, on a machine's page: its machine link and its kernel link,
  how each is carried and how it is doing, the streams open on the
  machine link, and what happened to each link lately
  (`Loopyard.WireWatch`). A LiveView of its own inside the machine's page,
  so a sample every ten seconds redraws this and nothing else.

  Owners and members alike see it: it holds counts, times and addresses
  on the machine's own network, nothing that lets anyone in.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Agents, Machines, WireWatch}
  alias Loopyard.WireWatch.Link
  alias LoopyardRunner.WireMeter
  alias LoopyardWeb.UI.Vitals, as: UIVitals

  @shown_periods 8
  # A send waiting this long is said; this long and more is a warning
  # (`Loopyard.WireWatch.Link`'s threshold).
  @say_wait_ms 5_000

  @impl true
  def mount(_params, %{"id" => id}, socket) do
    if connected?(socket), do: WireWatch.subscribe()
    {:ok, socket |> assign(id: id) |> look(), layout: false}
  end

  @impl true
  def handle_info({:wire, id}, %{assigns: %{id: id}} = socket), do: {:noreply, look(socket)}
  def handle_info(_other, socket), do: {:noreply, socket}

  defp look(socket) do
    id = socket.assigns.id
    now = Loopyard.now()
    machine = Machines.get(id)
    local? = match?(%{local: true}, machine)
    links = WireWatch.machine(id)
    facts = Machines.facts(id)
    {tone, line} = WireWatch.health(links, local?, now)

    assign(socket,
      now: now,
      local?: local?,
      tone: tone,
      line: line,
      up_for: up_for(links.machine, now),
      groups:
        for {which, label} <- [machine: "Machine link", kernel: "Kernel link"],
            not (which == :kernel and local?) do
          group(which, label, links[which], facts, now)
        end,
      kernel_note: local? && "This Mac has no kernel link: Loopyard runs its runner itself.",
      open_streams: streams(id, links.machine, now),
      past: past(links, now)
    )
  end

  # --- each link ---

  defp group(which, label, nil, _facts, _now) do
    %{
      which: which,
      label: label,
      facts: [],
      rows: [],
      empty:
        if(which == :kernel,
          do: "Not linked since Loopyard started. A machine on an older program has none.",
          else: "Not linked since Loopyard started."
        )
    }
  end

  defp group(which, label, link, facts, now) do
    remote = link.remote || %{}

    %{
      which: which,
      label: label,
      empty: nil,
      tone: state_tone(link),
      facts: [
        {"State", state_words(link, now)},
        {"Carried", carried(link, if(which == :machine, do: facts, else: %{}))},
        {"Secured", secured(link)},
        {"Reconnects", reconnects(link, now)},
        {"Messages waiting", waiting(link)}
      ],
      rows:
        if(link.state == :down,
          do: [],
          else: [
            %{
              name: "Round trip",
              note: round_trip_note(link, remote, now),
              figure: link.rtt_ms && ms(link.rtt_ms),
              points: points(link, :rtt)
            },
            %{
              name: "Received",
              note: "#{bytes(link.bytes_in)} since up",
              figure: rate(last(link, :in)),
              points: points(link, :in)
            },
            %{
              name: "Sent",
              note: "#{bytes(link.bytes_out)} since up",
              figure: rate(last(link, :out)),
              points: points(link, :out)
            },
            %{
              name: "Messages",
              note:
                case last(link, :msgs_out) do
                  n when is_number(n) -> "received; #{per_minute(n)} sent"
                  _ -> "received"
                end,
              figure: per_minute(last(link, :msgs_in)),
              points: points(link, :msgs_in)
            }
          ]
        )
    }
  end

  defp state_tone(%{state: :down}), do: :bad
  defp state_tone(%{state: :degraded}), do: :warn
  defp state_tone(_), do: nil

  defp state_words(%{state: :up} = link, now), do: "Up for #{Link.seconds(now - link.up_at)}"

  defp state_words(%{state: :degraded} = link, now),
    do:
      "#{link.why}. Up for #{Link.seconds(now - link.up_at)}, last heard #{ago(link.heard_at, now)}"

  defp state_words(%{state: :down} = link, now) do
    from = (List.first(link.periods) || %{from: now}).from
    "Down for #{Link.seconds(now - from)}. Last heard #{ago(link.heard_at, now)}"
  end

  defp carried(%{via: :local}, _facts),
    do: "On this Mac, through a socket file only Loopyard's user can open"

  defp carried(%{via: :relayed}, _facts), do: "Through the relay"

  # Where the connection comes from, as Tether saw it; the machine's own
  # word for its address when Tether has not said (no sample yet).
  defp carried(%{via: :direct} = link, facts) do
    case address(link[:address]) || facts["address"] do
      nil -> "Direct"
      from -> "Direct, from #{from}"
    end
  end

  defp carried(_link, _facts), do: nil

  defp address({ip, _port}) do
    case :inet.ntoa(ip) do
      {:error, _} -> nil
      text -> List.to_string(text)
    end
  end

  defp address(_), do: nil

  # The session's own TLS version and cipher, as Tether read them when
  # the connection came up.
  defp secured(%{carrier: :local, revision: r}),
    do: "On this Mac, through its socket file: no TLS. Tether revision #{r || "?"}"

  defp secured(%{tls: %{version: version, cipher: cipher}, revision: r}),
    do: "#{tls_version(version)}, #{cipher}, Tether revision #{r || "?"}"

  defp secured(%{carrier: :tls, revision: r}), do: "TLS, Tether revision #{r || "?"}"
  defp secured(%{revision: r}) when is_integer(r), do: "Tether revision #{r}"
  defp secured(_link), do: nil

  defp tls_version(version) do
    case to_string(version) do
      "tlsv" <> n -> "TLS " <> n
      other -> other
    end
  end

  defp round_trip_note(link, remote, now) do
    [
      is_integer(remote["rtt_ms"]) && "#{ms(remote["rtt_ms"])} at the machine",
      case Link.answered_ago(link, now) do
        nil -> nil
        age -> "last answered #{ago(now - age, now)}"
      end,
      case Link.unanswered(link) do
        0 -> nil
        1 -> "1 ping unanswered"
        n -> "#{n} pings unanswered"
      end
    ]
    |> Enum.filter(& &1)
    |> case do
      [] -> "Tether's ping, every 15 s"
      parts -> Enum.join(parts, ", ")
    end
  end

  defp reconnects(link, now) do
    hour = Link.reconnects(link, now, :timer.hours(1))
    day = Link.reconnects(link, now, :timer.hours(24))

    last =
      case List.last(link.drops) do
        nil -> nil
        at -> "last dropped #{ago(at, now)}"
      end

    counts =
      if day == 0,
        do: "None in the last day",
        else: "#{hour} in the last hour, #{day} in the last day"

    Enum.join(Enum.filter([counts, last], & &1), ", ")
  end

  defp waiting(%{state: :down}), do: nil

  defp waiting(%{unacknowledged: 0, unhandled: 0, send_queue: 0, window: window})
       when is_integer(window),
       do: "None (room for #{thousands(window)})"

  defp waiting(link) do
    [
      link.unacknowledged > 0 &&
        "#{thousands(link.unacknowledged)} of #{thousands(link.window || 0)} not yet taken by the other side",
      link.unhandled > 0 && "#{thousands(link.unhandled)} here to handle",
      link.send_queue > 0 && "#{bytes(link.send_queue)} to write"
    ]
    |> Enum.filter(& &1)
    |> case do
      [] -> nil
      parts -> Enum.join(parts, ", ")
    end
  end

  # --- streams on the machine link ---

  defp streams(_id, nil, _now), do: nil
  defp streams(_id, %{state: :down}, _now), do: nil

  defp streams(id, link, now) do
    there = Map.new(get_in(link, [:remote, "streams"]) || [], &{&1["id"], &1})
    kinds = WireMeter.kinds(:server, Loopyard.Wire.Shapes.protocol(), id)

    rows =
      case link[:streams] do
        # Every stream open on the link, one row each, as Tether keeps it.
        open when is_list(open) ->
          for s <- open, do: stream_row(s, there[s.id] || %{}, now)

        # The connection could not say: by kind, as its telemetry counts them.
        nil ->
          for {kind, %{open: n}} <- kinds, n > 0 do
            %{
              id: kind,
              title: "#{n} #{kind} #{if n == 1, do: "stream", else: "streams"}",
              sub: "Counted by kind",
              open_for: nil,
              in: nil,
              out: nil,
              wait: nil,
              wait_tone: nil
            }
          end
      end

    {closed, bytes_in, bytes_out} =
      Enum.reduce(kinds, {0, 0, 0}, fn {_kind, k}, {n, i, o} ->
        {n + k.closed, i + k.in, o + k.out}
      end)

    %{
      rows: rows,
      closed:
        closed > 0 &&
          "#{thousands(closed)} carried and closed since Loopyard started: #{bytes(bytes_in)} received, #{bytes(bytes_out)} sent."
    }
  end

  # A send waiting on credit here is this side's; there, the machine's
  # (its report's, which a machine on an older program may not have).
  defp stream_row(s, remote, now) do
    there = if is_integer(remote["waiting_ms"]), do: remote["waiting_ms"], else: 0
    wait = max(s.waiting_ms, there)
    where = if there > s.waiting_ms, do: "at the machine", else: "here"
    {title, sub} = what(s.kind, s.about)

    %{
      id: s.id,
      title: title,
      sub: sub,
      open_for: Link.seconds(max(now - s.opened_at, 0)),
      in: bytes(s.in),
      out: bytes(s.out),
      wait: wait >= @say_wait_ms && "Waiting #{where} for #{Link.seconds(wait)}",
      wait_tone: if(wait >= Link.thresholds().stream_wait_ms, do: :warn)
    }
  end

  defp what("port", [proc, port | _]) when is_binary(proc) and is_integer(port),
    do: {"Port #{port}", agent_name(proc)}

  defp what("service", ["shell" | _]), do: {"Terminal", nil}

  defp what("service", ["screen-viewer" | _]),
    do: {"Screen Sharing", "Another machine's screen, shown here"}

  defp what("service", [name | _]) when is_binary(name), do: {String.capitalize(name), nil}
  defp what("shell", _about), do: {"Terminal", nil}

  defp what(kind, about) do
    {proc, rest} = Enum.split_with(about, &(is_binary(&1) and agent_name(&1) != nil))

    {String.capitalize(kind) <> Enum.map_join(rest, "", &" #{&1}"),
     case proc do
       [p | _] -> agent_name(p)
       [] -> nil
     end}
  end

  defp agent_name(proc) when is_binary(proc) do
    case String.split(proc, ".") do
      [id, _incarnation] ->
        case Agents.get(id) do
          %{name: name} when is_binary(name) -> name
          _ -> nil
        end

      _ ->
        nil
    end
  end

  # --- what happened ---

  defp past(links, now) do
    for {which, label} <- [machine: "Machine link", kernel: "Kernel link"],
        link = links[which],
        p <- link.periods do
      {which, label, p}
    end
    |> Enum.sort_by(fn {_, _, p} -> -p.from end)
    |> Enum.take(@shown_periods)
    |> Enum.map(fn {which, label, p} ->
      %{
        key: "#{which}-#{p.from}-#{p.state}",
        title: period_title(p),
        tone: if(p.to == nil, do: state_tone(p)),
        sub:
          if(p.to,
            do: "#{label}, #{ago(p.from, now)}, for #{Link.seconds(p.to - p.from)}",
            else: "#{label}, since #{ago(p.from, now)}"
          )
      }
    end)
  end

  defp period_title(%{state: :up, via: via}), do: "Up, " <> way(via)
  defp period_title(%{state: :down}), do: "Down"
  defp period_title(%{state: :degraded, why: why}), do: why || "Unsteady"

  defp way(:local), do: "on this Mac"
  defp way(:direct), do: "direct"
  defp way(:relayed), do: "through the relay"
  defp way(_), do: "linked"

  # --- words and figures ---

  defp up_for(%{state: state, up_at: at} = link, now) when state != :down do
    case Link.answered_ago(link, now) do
      nil -> "up for #{Link.seconds(now - at)}"
      age -> "up for #{Link.seconds(now - at)}, last round trip #{ago(now - age, now)}"
    end
  end

  defp up_for(_link, _now), do: nil

  defp ago(nil, _now), do: "a while ago"
  defp ago(at, now) when now - at < 2_000, do: "just now"
  defp ago(at, now), do: Link.seconds(now - at) <> " ago"

  defp points(link, key), do: for(p <- link.history, do: {p.at, p[key]})

  defp last(link, key) do
    Enum.find_value(Enum.reverse(link.history), fn p -> p[key] end)
  end

  defp ms(n) when n < 1_000, do: "#{n} ms"
  defp ms(n), do: Link.seconds(n)

  defp per_minute(n) when is_number(n), do: "#{round(n)}/min"
  defp per_minute(_), do: nil

  defp rate(nil), do: nil
  defp rate(n), do: bytes(round(n)) <> "/s"

  defp bytes(n) when is_integer(n) and n >= 1_000_000_000,
    do: "#{Float.round(n / 1_000_000_000, 1)} GB"

  defp bytes(n) when is_integer(n) and n >= 1_000_000, do: "#{Float.round(n / 1_000_000, 1)} MB"
  defp bytes(n) when is_integer(n) and n >= 1_000, do: "#{div(n, 1_000)} KB"
  defp bytes(n) when is_integer(n), do: "#{n} B"
  defp bytes(_), do: nil

  @impl true
  def render(assigns) do
    ~H"""
    <div id={"wire-" <> @id} data-wire>
      <p id="wire-health" class="px-mid text-body">
        <span class={@tone && tone_class(@tone)}>{@line}</span><span
          :if={@tone == nil and @up_for}
          class={quiet_class()}
        >{", " <> @up_for}</span>
      </p>

      <div class="grid grid-cols-1 gap-x-major gap-y-major pt-major lg:grid-cols-2">
        <div :for={g <- @groups} id={"wire-#{g.which}"} class="min-w-0">
          <h3 class="placard truncate px-mid pb-minor">{g.label}</h3>
          <.note :if={g.empty} quiet class="px-mid">{g.empty}</.note>
          <div :if={!g.empty} class="space-y-near">
            <.facts facts={g.facts} />
            <UIVitals.series_rows
              :if={g.rows != []}
              id={"wire-#{g.which}-series"}
              rows={g.rows}
              end_at={@now}
            />
          </div>
        </div>
        <div :if={@kernel_note} id="wire-kernel" class="min-w-0">
          <h3 class="placard truncate px-mid pb-minor">Kernel link</h3>
          <.note quiet class="px-mid">{@kernel_note}</.note>
        </div>
      </div>

      <div :if={@open_streams} id="wire-streams" class="pt-major">
        <h3 class="placard truncate px-mid pb-minor">Streams on the machine link</h3>
        <.note :if={@open_streams.rows == []} quiet class="px-mid">None open.</.note>
        <.listing
          :if={@open_streams.rows != []}
          lead="Stream"
          cols={["Open for", "Received", "Sent"]}
          ends={["Open for", "Received", "Sent"]}
        >
          <.listing_row :for={s <- @open_streams.rows} id={"wire-stream-#{s.id}"}>
            <:title>{s.title}</:title>
            <:sub :if={s.sub}>{s.sub}</:sub>
            <:aside :if={s.wait}>
              <span class={s.wait_tone && tone_class(s.wait_tone)}>{s.wait}</span>
            </:aside>
            <:cell label="Open for" end blank={!s.open_for}>
              <span class="tabular-nums">{s.open_for}</span>
            </:cell>
            <:cell label="Received" end blank={!s.in}>
              <span class="tabular-nums">{s.in}</span>
            </:cell>
            <:cell label="Sent" end blank={!s.out}>
              <span class="tabular-nums">{s.out}</span>
            </:cell>
          </.listing_row>
        </.listing>
        <.note :if={@open_streams.closed} small quiet class="px-mid pt-near">
          {@open_streams.closed}
        </.note>
      </div>

      <div :if={@past != []} id="wire-history" class="pt-major">
        <h3 class="placard truncate px-mid pb-minor">Lately</h3>
        <.listing lead="What happened" cols={[]}>
          <.listing_row :for={p <- @past} id={"wire-past-" <> p.key}>
            <:title><span class={p.tone && tone_class(p.tone)}>{p.title}</span></:title>
            <:sub>{p.sub}</:sub>
          </.listing_row>
        </.listing>
      </div>
    </div>
    """
  end
end
