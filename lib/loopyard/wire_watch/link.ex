defmodule Loopyard.WireWatch.Link do
  @moduledoc """
  One link of one machine (its machine link or its kernel link) as the
  Wire section shows it, and how it changes: plain data and pure
  functions, so every transition is tested without a network
  (`Loopyard.WireWatch` feeds it).

      %{
        which: :machine | :kernel,
        state: :up | :degraded | :down,
        pid: pid,                       # the connection here, while there is one
        via: :local | :direct | :relayed,
        carrier: :tls | :local,         # Tether's link kind
        tls: %{version: :"tlsv1.3", cipher: "TLS_AES_256_GCM_SHA384"} | nil,  # the session's
        address: {ip, port} | nil,      # the far end, over TCP and TLS
        revision: 6,                    # Tether's wire revision spoken
        up_at: ms, heard_at: ms,        # this connection came up; last heard
        rtt_ms: 12, bytes_in: n, bytes_out: n,   # this side, this connection
        answered_at: ms, unanswered: n, # last ping answered; pings not yet answered
        unacknowledged: n, window: n, unhandled: n, send_queue: bytes, pending: n,
        why: "Slow: round trip 1.2 s",  # while degraded
        streams: [%{id:, kind:, ...}] | nil,  # open now (`WireMeter.streams/1`), nil when not known
        history: [%{at:, rtt:, in:, out:, msgs_in:, msgs_out:}],  # 30 min, oldest first
        periods: [%{state:, via:, from:, to:, why:}],             # newest first, 40 at most
        ups: [ms], drops: [ms],         # reconnects and drops in the last day
        remote: %{...}                  # what the machine said of its side, with `at`
      }

  ## Degraded

  A link is degraded when, for three samples in a row (a sample each
  ten seconds), one of these holds; it is well again after three samples
  in a row with none:

    * nothing heard from the other side for 35 s (Tether pings every 15 s:
      two pings missed);
    * pings going unanswered, at either end: three in a row not answered
      (`Tether.info/1`'s `unanswered_pings`; one or two is a busy link), or
      no ping answered for 50 s (`answered_ms`) on a connection that has
      had one answered. Frames can still arrive while pings wait (a stream
      filling the link), which the 35 s rule does not see;
    * a round trip, at either end, of a second or more;
    * a stream waiting on the other side's credit for 15 s or more;
    * messages backing up: 80% of the cast window not yet acknowledged,
      or 4 MB waiting to be written;
    * three reconnects or more in the last hour.

  Up and down are not sampled: a link is down the moment its connection
  ends, and up the moment one is welcomed.
  """

  @window_ms :timer.minutes(30)
  @day_ms :timer.hours(24)
  @hour_ms :timer.hours(1)
  @periods 40

  @samples_to_change 3
  @quiet_ms 35_000
  @unanswered_pings 3
  @unanswered_ms 50_000
  @slow_ms 1_000
  @stream_wait_ms 15_000
  @backlog_share 0.8
  @backlog_bytes 4 * 1_048_576
  @flaps 3

  @doc false
  def thresholds,
    do: %{
      samples: @samples_to_change,
      quiet_ms: @quiet_ms,
      unanswered_pings: @unanswered_pings,
      unanswered_ms: @unanswered_ms,
      slow_ms: @slow_ms,
      stream_wait_ms: @stream_wait_ms,
      backlog_share: @backlog_share,
      backlog_bytes: @backlog_bytes,
      flaps: @flaps
    }

  @doc """
  A connection was welcomed on `pid`, `via` a way, at `now`. On a link
  down, a reconnect; on one up on another connection, a move (from the
  relay to direct, say), which is not a drop.
  """
  def up(nil, which, pid, via, now) do
    %{
      which: which,
      state: :up,
      pid: pid,
      via: via,
      carrier: nil,
      tls: nil,
      address: nil,
      revision: nil,
      up_at: now,
      heard_at: now,
      rtt_ms: nil,
      answered_at: nil,
      unanswered: 0,
      streams: [],
      bytes_in: 0,
      bytes_out: 0,
      unacknowledged: 0,
      window: nil,
      unhandled: 0,
      send_queue: 0,
      pending: 0,
      why: nil,
      bad: 0,
      good: 0,
      other: 0,
      base: nil,
      remote_base: nil,
      history: [],
      periods: [%{state: :up, via: via, from: now, to: nil, why: nil}],
      ups: [],
      drops: [],
      remote: nil
    }
  end

  def up(%{pid: pid} = link, _which, pid, via, _now) when link.state != :down,
    do: %{link | via: via}

  def up(link, _which, pid, via, now) do
    reconnect? = link.state == :down

    %{
      link
      | state: :up,
        pid: pid,
        via: via,
        up_at: now,
        heard_at: now,
        rtt_ms: nil,
        answered_at: nil,
        unanswered: 0,
        tls: nil,
        address: nil,
        streams: [],
        bytes_in: 0,
        bytes_out: 0,
        why: nil,
        bad: 0,
        good: 0,
        other: 0,
        base: nil,
        ups: if(reconnect?, do: day(link.ups ++ [now], now), else: link.ups),
        periods: period(link.periods, :up, via, now, nil)
    }
  end

  @doc "The connection `pid` ended at `now`: down, unless another has taken its place."
  def down(%{pid: pid, state: state} = link, pid, now) when state != :down do
    %{
      link
      | state: :down,
        pid: nil,
        why: nil,
        bad: 0,
        good: 0,
        other: 0,
        base: nil,
        drops: day(link.drops ++ [now], now),
        periods: period(link.periods, :down, link.via, now, nil)
    }
  end

  def down(link, _pid, _now), do: link

  @doc """
  A sample of the connection at `now`: `info` is `Tether.info/1`'s (nil
  when it did not answer), `streams` the streams open on it
  (`LoopyardRunner.WireMeter.streams/1`, nil when it could not say),
  `messages` the messages handled
  here from it so far. Takes the figures, adds a point to the history and
  moves between up and degraded as the thresholds say.
  """
  def sample(%{state: :down} = link, _info, _streams, _messages, _now), do: link

  def sample(link, info, streams, messages, now) do
    link
    |> figures(info, now)
    |> point(info, messages, now)
    |> Map.put(:streams, streams)
    |> judge(now)
  end

  @doc """
  What the machine said of its side of this link (a part of its runner's
  vitals report), at `now`.
  """
  def remote(nil, _report, _now), do: nil

  def remote(link, report, now) when is_map(report) do
    msgs = report["messages"]

    # Messages it handled: the ones this side sent, a minute's worth.
    {rate, base} =
      case link.remote_base do
        {at, n} when is_integer(msgs) and msgs >= n and now > at ->
          {(msgs - n) * 60_000 / (now - at), {now, msgs}}

        _ ->
          {nil, if(is_integer(msgs), do: {now, msgs})}
      end

    history =
      case {rate, List.last(link.history)} do
        {rate, %{} = last} when is_number(rate) ->
          List.replace_at(link.history, -1, Map.put(last, :msgs_out, rate))

        _ ->
          link.history
      end

    %{link | remote: Map.put(report, "at", now), remote_base: base, history: history}
  end

  def remote(link, _report, _now), do: link

  defp figures(link, nil, _now), do: link

  defp figures(link, info, now) do
    quiet = info[:quiet_ms]
    answered = info[:answered_ms]

    %{
      link
      | carrier: info[:link] || link.carrier,
        tls: info[:tls] || link.tls,
        address: info[:address] || link.address,
        revision: info[:revision] || link.revision,
        heard_at: if(is_integer(quiet), do: now - quiet, else: link.heard_at),
        rtt_ms: info[:rtt_ms] || link.rtt_ms,
        answered_at: if(is_integer(answered), do: now - answered, else: link.answered_at),
        unanswered: info[:unanswered_pings] || 0,
        bytes_in: info[:bytes_in] || link.bytes_in,
        bytes_out: info[:bytes_out] || link.bytes_out,
        unacknowledged: info[:unacknowledged] || 0,
        window: get_in(info, [:cast_window, :casts]) || link.window,
        unhandled: info[:unhandled] || 0,
        send_queue: info[:send_queue] || 0,
        pending: info[:pending] || 0
    }
  end

  # Rates since the sample before, on the same connection; a gap where
  # there was none (a new connection, a missed sample).
  defp point(link, info, messages, now) do
    here = %{at: now, in: link.bytes_in, out: link.bytes_out, msgs: messages}

    rate = fn a, b, dt, per -> if a >= b, do: (a - b) * per / dt end

    point =
      case link.base do
        %{at: at} = base when info != nil and now > at ->
          dt = now - at

          %{
            at: now,
            rtt: link.rtt_ms,
            in: rate.(here.in, base.in, dt, 1000),
            out: rate.(here.out, base.out, dt, 1000),
            msgs_in: rate.(messages, base.msgs, dt, 60_000),
            msgs_out: nil
          }

        _ ->
          %{at: now, rtt: link.rtt_ms, in: nil, out: nil, msgs_in: nil, msgs_out: nil}
      end

    since = now - @window_ms

    %{
      link
      | base: if(info, do: here),
        history: Enum.drop_while(link.history ++ [point], &(&1.at < since))
    }
  end

  defp judge(link, now) do
    problem = problem(link, now)

    case {link.state, problem} do
      {:up, nil} ->
        %{link | bad: 0, good: 0}

      {:up, why} ->
        bad = link.bad + 1

        if bad >= @samples_to_change,
          do: %{
            link
            | state: :degraded,
              why: why,
              bad: 0,
              good: 0,
              periods: period(link.periods, :degraded, link.via, now, why)
          },
          else: %{link | bad: bad, good: 0}

      {:degraded, nil} ->
        good = link.good + 1

        if good >= @samples_to_change,
          do: %{
            link
            | state: :up,
              why: nil,
              bad: 0,
              good: 0,
              periods: period(link.periods, :up, link.via, now, nil)
          },
          else: %{link | good: good, other: 0}

      # Another reason that holds as long: a period of its own.
      {:degraded, why} ->
        [current | _] = link.periods

        cond do
          reason(why) == reason(current.why) ->
            %{link | why: why, good: 0, other: 0}

          link.other + 1 >= @samples_to_change ->
            %{
              link
              | why: why,
                good: 0,
                other: 0,
                periods: period(link.periods, :degraded, link.via, now, why)
            }

          true ->
            %{link | why: why, good: 0, other: link.other + 1}
        end
    end
  end

  # What kind of trouble words say, without their figures.
  defp reason(nil), do: nil
  defp reason(why), do: why |> String.split(~r/\d/, parts: 2) |> hd()

  @doc """
  What is wrong with the link now, in words, or nil: the first of the
  thresholds (see the moduledoc) it is past.
  """
  def problem(link, now) do
    quiet = now - (link.heard_at || now)
    rtt = Enum.max([link.rtt_ms || 0, get_in(link, [:remote, "rtt_ms"]) || 0])
    wait = longest_wait(link)
    flaps = reconnects(link, now, @hour_ms)
    pings = unanswered(link)
    answered = answered_ago(link, now)

    cond do
      quiet >= @quiet_ms ->
        "Not heard from for #{seconds(quiet)}"

      pings >= @unanswered_pings or (is_integer(answered) and answered >= @unanswered_ms) ->
        pings_words(pings, answered)

      rtt >= @slow_ms ->
        "Slow: round trip #{seconds(rtt)}"

      wait >= @stream_wait_ms ->
        "A stream has been waiting #{seconds(wait)}"

      casts_backlog?(link) ->
        "Messages backing up: #{link.unacknowledged} not yet taken"

      (link.send_queue || 0) >= @backlog_bytes ->
        "Messages backing up: #{div(link.send_queue, 1_048_576)} MB waiting to be sent"

      flaps >= @flaps ->
        "Reconnected #{flaps} times in the last hour"

      true ->
        nil
    end
  end

  defp casts_backlog?(link),
    do:
      is_integer(link.window) and link.window > 0 and
        link.unacknowledged >= link.window * @backlog_share

  defp pings_words(pings, answered) do
    last = if is_integer(answered), do: "; last round trip #{seconds(answered)} ago", else: ""

    if pings > 0,
      do: "#{pings} pings unanswered" <> last,
      else: "No ping answered for #{seconds(answered)}"
  end

  @doc "Pings not yet answered, the more of either end's count (0 when neither said)."
  def unanswered(link) do
    there = get_in(link, [:remote, "unanswered_pings"])
    max(link[:unanswered] || 0, if(is_integer(there), do: there, else: 0))
  end

  @doc """
  Since a ping was last answered on this connection, in ms at `now`: the
  longer of this end's and the machine's (as its last report said it), or
  nil when neither has had one answered (a machine from before Tether said
  it says nothing).
  """
  def answered_ago(link, now) do
    here = if is_integer(link[:answered_at]), do: max(now - link.answered_at, 0)

    there =
      case link[:remote] do
        %{"answered_ms" => ms} when is_integer(ms) -> ms
        _ -> nil
      end

    case Enum.reject([here, there], &is_nil/1) do
      [] -> nil
      ages -> Enum.max(ages)
    end
  end

  @doc "How long the longest-waiting stream has waited, at either end, in ms."
  def longest_wait(link) do
    here = for s <- link[:streams] || [], do: s.waiting_ms

    there =
      for %{"waiting_ms" => ms} <- get_in(link, [:remote, "streams"]) || [],
          is_integer(ms),
          do: ms

    Enum.max(here ++ there, fn -> 0 end)
  end

  @doc "Reconnects in the last `span` ms."
  def reconnects(link, now, span), do: Enum.count(link.ups, &(&1 > now - span))

  @doc "Drops in the last `span` ms."
  def drops(link, now, span), do: Enum.count(link.drops, &(&1 > now - span))

  defp day(times, now), do: times |> Enum.drop_while(&(&1 <= now - @day_ms)) |> Enum.take(-1000)

  # The period before ends at `now`, and this one starts.
  defp period([last | rest], state, via, now, why),
    do:
      Enum.take(
        [%{state: state, via: via, from: now, to: nil, why: why}, %{last | to: now} | rest],
        @periods
      )

  defp period([], state, via, now, why),
    do: [%{state: state, via: via, from: now, to: nil, why: why}]

  @doc "A duration in words for these lines: `40 s`, `1.2 s`, `3 min`, `2 h`."
  def seconds(ms) when ms < 10_000,
    do: "#{Float.round(ms / 1000, 1)} s" |> String.replace(".0 s", " s")

  def seconds(ms) when ms < 120_000, do: "#{div(ms, 1000)} s"
  def seconds(ms) when ms < 7_200_000, do: "#{div(ms, 60_000)} min"
  def seconds(ms), do: "#{div(ms, 3_600_000)} h"
end
