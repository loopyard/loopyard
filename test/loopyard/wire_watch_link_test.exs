defmodule Loopyard.WireWatch.LinkTest do
  # How one link moves between up, degraded and down, from samples alone:
  # every transition, that it does not flap, and that what it keeps is bounded.
  use ExUnit.Case, async: true

  alias Loopyard.WireWatch.Link

  @t0 1_800_000_000_000

  defp pid, do: spawn(fn -> :ok end)

  defp info(over \\ %{}) do
    Map.merge(
      %{
        link: :tls,
        revision: 6,
        quiet_ms: 1_000,
        rtt_ms: 20,
        bytes_in: 0,
        bytes_out: 0,
        unacknowledged: 0,
        cast_window: %{casts: 50_000, bytes: 1},
        unhandled: 0,
        send_queue: 0,
        pending: 0
      },
      over
    )
  end

  # `n` samples ten seconds apart from `at`, each with `info`.
  defp samples(link, n, at, info) do
    Enum.reduce(1..n, {link, at}, fn _, {l, t} ->
      {Link.sample(l, info, [], 0, t + 10_000), t + 10_000}
    end)
  end

  test "up, degraded after three slow samples (not two), recovered after three good ones" do
    p = pid()
    link = Link.up(nil, :machine, p, :direct, @t0)
    assert link.state == :up
    assert [%{state: :up, via: :direct, to: nil}] = link.periods

    {link, at} = samples(link, 2, @t0, info(%{rtt_ms: 1_500}))
    assert link.state == :up, "two slow samples are not enough to change"

    {link, at} = samples(link, 1, at, info(%{rtt_ms: 1_500}))
    assert link.state == :degraded
    assert link.why == "Slow: round trip 1.5 s"
    assert [%{state: :degraded, to: nil}, %{state: :up, to: closed} | _] = link.periods
    assert closed == at

    # One good sample in the middle of slow ones does not recover it.
    {link, at} = samples(link, 2, at, info())
    {link, at} = samples(link, 1, at, info(%{rtt_ms: 1_500}))
    assert link.state == :degraded

    {link, at} = samples(link, 3, at, info())
    assert link.state == :up
    assert [%{state: :up, to: nil}, %{state: :degraded, from: from, to: to} | _] = link.periods
    assert to > from
    assert to == at
  end

  test "another reason that holds three samples is a period of its own; a passing one is not" do
    link = Link.up(nil, :machine, pid(), :direct, @t0)
    {link, at} = samples(link, 3, @t0, info(%{rtt_ms: 1_500}))
    assert link.state == :degraded

    waiting = [%{id: 1, waiting_ms: 20_000}]
    sample = fn l, t, i, s -> Link.sample(l, i, s, 0, t) end

    # One sample of a stream waiting (the round trip back to normal): the same period.
    link = sample.(link, at + 10_000, info(), waiting)
    link = sample.(link, at + 20_000, info(%{rtt_ms: 1_500}), [])
    assert [%{state: :degraded, why: "Slow: round trip 1.5 s"} | _] = link.periods

    link =
      Enum.reduce(3..5, link, fn n, l -> sample.(l, at + n * 10_000, info(), waiting) end)

    assert [%{state: :degraded, why: "A stream has been waiting 20 s"}, %{state: :degraded} | _] =
             link.periods
  end

  test "down and back: a drop, then a reconnect, each counted" do
    p = pid()
    link = Link.up(nil, :machine, p, :direct, @t0)
    dropped = @t0 + 60_000
    link = Link.down(link, p, dropped)
    assert link.state == :down
    assert link.pid == nil
    assert link.drops == [dropped]
    assert [%{state: :down, to: nil}, %{state: :up, to: ^dropped}] = link.periods

    # A sample of a link that is down changes nothing.
    assert Link.sample(link, info(), [], 0, @t0 + 70_000) == link

    back = @t0 + 90_000
    link = Link.up(link, :machine, pid(), :direct, back)
    assert link.state == :up
    assert link.ups == [back]
    assert Link.reconnects(link, @t0 + 100_000, :timer.hours(1)) == 1
    assert [%{state: :up}, %{state: :down, from: ^dropped, to: ^back} | _] = link.periods
  end

  test "the end of a connection another has replaced is not a drop" do
    old = pid()
    new = pid()
    link = Link.up(nil, :machine, old, :relayed, @t0)
    link = Link.up(link, :machine, new, :direct, @t0 + 5_000)
    link = Link.down(link, old, @t0 + 6_000)

    assert link.state == :up
    assert link.pid == new
    assert link.drops == []
    assert link.ups == [], "a move is not a reconnect"
  end

  test "direct to the relay and back are events, with what carried each" do
    a = pid()
    link = Link.up(nil, :machine, a, :direct, @t0)
    link = Link.down(link, a, @t0 + 10_000)
    b = pid()
    link = Link.up(link, :machine, b, :relayed, @t0 + 25_000)
    c = pid()
    link = Link.up(link, :machine, c, :direct, @t0 + 85_000)
    link = Link.down(link, b, @t0 + 86_000)

    assert link.via == :direct
    assert link.state == :up

    assert [
             %{state: :up, via: :direct, from: f1, to: nil},
             %{state: :up, via: :relayed, from: f2, to: t2},
             %{state: :down, from: f3, to: t3},
             %{state: :up, via: :direct, from: f4, to: t4}
           ] = link.periods

    assert {f1, f2, t2, f3, t3, f4, t4} ==
             {@t0 + 85_000, @t0 + 25_000, @t0 + 85_000, @t0 + 10_000, @t0 + 25_000, @t0,
              @t0 + 10_000}
  end

  test "each measured fact can degrade a link, in words" do
    link = Link.up(nil, :machine, pid(), :direct, @t0)
    now = @t0 + 100_000

    sampled = fn info, streams -> Link.sample(link, info, streams, 0, now) end

    assert Link.problem(sampled.(info(%{quiet_ms: 40_000}), []), now) ==
             "Not heard from for 40 s"

    waiting = [%{id: 1, waiting_ms: 41_000}]
    assert Link.problem(sampled.(info(), waiting), now) == "A stream has been waiting 41 s"

    assert Link.problem(sampled.(info(%{unacknowledged: 45_000}), []), now) ==
             "Messages backing up: 45000 not yet taken"

    assert Link.problem(sampled.(info(%{send_queue: 5 * 1_048_576}), []), now) ==
             "Messages backing up: 5 MB waiting to be sent"

    # The machine's side counts too: its round trip and its waiting streams.
    there = Link.remote(link, %{"rtt_ms" => 2_000, "streams" => []}, now)
    assert Link.problem(Link.sample(there, info(), [], 0, now), now) == "Slow: round trip 2 s"

    there = Link.remote(link, %{"streams" => [%{"id" => 3, "waiting_ms" => 20_000}]}, now)
    assert Link.problem(Link.sample(there, info(), [], 0, now), now) =~ "waiting 20 s"

    assert Link.problem(sampled.(info(), []), now) == nil
  end

  test "pings going unanswered degrade it, at either end, and say when a round trip last finished" do
    link = Link.up(nil, :machine, pid(), :direct, @t0)
    now = @t0 + 100_000
    sampled = fn info -> Link.sample(link, info, [], 0, now) end

    # One or two unanswered is a busy link: nothing said.
    assert Link.problem(sampled.(info(%{unanswered_pings: 2, answered_ms: 20_000})), now) == nil

    assert Link.problem(sampled.(info(%{unanswered_pings: 3, answered_ms: 46_000})), now) ==
             "3 pings unanswered; last round trip 46 s ago"

    # None waiting, but none answered for 50 s (a new count on the far end).
    assert Link.problem(sampled.(info(%{unanswered_pings: 0, answered_ms: 55_000})), now) ==
             "No ping answered for 55 s"

    # Frames still arriving (quiet is low) does not hide it.
    assert Link.problem(
             sampled.(info(%{quiet_ms: 100, unanswered_pings: 4, answered_ms: 61_000})),
             now
           ) =~ "4 pings unanswered"

    # The machine's own count, from its report.
    there = Link.remote(link, %{"unanswered_pings" => 3, "answered_ms" => 47_000}, now)

    assert Link.problem(Link.sample(there, info(), [], 0, now), now) ==
             "3 pings unanswered; last round trip 47 s ago"

    # Three samples of it: degraded; then answered again, well after three more.
    {link, at} = samples(link, 3, @t0, info(%{unanswered_pings: 3, answered_ms: 50_000}))
    assert link.state == :degraded
    {link, _} = samples(link, 3, at, info(%{unanswered_pings: 0, answered_ms: 3_000}))
    assert link.state == :up
  end

  test "a machine whose report says nothing of pings or the TLS session (the program before) is judged on the rest" do
    link = Link.up(nil, :machine, pid(), :direct, @t0)
    now = @t0 + 100_000

    old_info =
      Map.drop(info(), [:tls, :address, :answered_ms, :unanswered_pings])

    there =
      Link.remote(
        link,
        %{
          "rtt_ms" => 30,
          "streams" => [%{"id" => 3, "kind" => "port", "waiting_ms" => 0}]
        },
        now
      )

    sampled = Link.sample(there, old_info, nil, 0, now)
    assert Link.problem(sampled, now) == nil
    assert Link.unanswered(sampled) == 0
    assert Link.answered_ago(sampled, now) == nil
    assert Link.longest_wait(sampled) == 0
    assert sampled.streams == nil
    assert sampled.tls == nil
  end

  test "the session's TLS and the far end's address are kept from Tether, and forgotten on a new connection" do
    link = Link.up(nil, :machine, pid(), :direct, @t0)
    tls = %{version: :"tlsv1.3", cipher: "TLS_AES_128_GCM_SHA256"}

    link =
      Link.sample(
        link,
        info(%{tls: tls, address: {{10, 0, 1, 77}, 50_000}, answered_ms: 2_000}),
        [],
        0,
        @t0 + 10_000
      )

    assert link.tls == tls
    assert link.address == {{10, 0, 1, 77}, 50_000}
    assert Link.answered_ago(link, @t0 + 15_000) == 7_000

    link = Link.down(link, link.pid, @t0 + 20_000)
    link = Link.up(link, :machine, pid(), :relayed, @t0 + 30_000)
    assert link.tls == nil and link.address == nil and link.answered_at == nil
  end

  test "repeated reconnects degrade it" do
    link =
      Enum.reduce(1..3, Link.up(nil, :machine, pid(), :direct, @t0), fn n, l ->
        l = Link.down(l, l.pid, @t0 + n * 60_000)
        Link.up(l, :machine, pid(), :direct, @t0 + n * 60_000 + 1_000)
      end)

    {link, _} = samples(link, 3, @t0 + 200_000, info())
    assert link.state == :degraded
    assert link.why == "Reconnected 3 times in the last hour"
  end

  test "rates come from bytes between samples on one connection" do
    link = Link.up(nil, :machine, pid(), :direct, @t0)
    link = Link.sample(link, info(%{bytes_in: 0, bytes_out: 0}), [], 0, @t0 + 10_000)
    link = Link.sample(link, info(%{bytes_in: 50_000, bytes_out: 10_000}), [], 6, @t0 + 20_000)

    assert %{in: 5_000.0, out: 1_000.0, msgs_in: 36.0, rtt: 20} = List.last(link.history)
    assert link.bytes_in == 50_000
  end

  test "what it keeps is bounded: half an hour of samples, forty periods, a day of drops" do
    link = Link.up(nil, :machine, pid(), :direct, @t0)
    {link, at} = samples(link, 400, @t0, info())
    assert length(link.history) <= 181
    assert hd(link.history).at >= at - :timer.minutes(30)

    link =
      Enum.reduce(1..100, link, fn n, l ->
        l = Link.down(l, l.pid, at + n * 1_000_000)
        Link.up(l, :machine, pid(), :direct, at + n * 1_000_000 + 1)
      end)

    assert length(link.periods) == 40
    assert length(link.drops) <= 87
    assert Enum.all?(link.drops, &(&1 > at + 100_000_000 - :timer.hours(24)))
  end
end
