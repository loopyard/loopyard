defmodule Loopyard.FleetTest do
  # The fleet as the monitoring page reads it, over a real agent with the
  # stand-in Claude behind it.
  use Loopyard.Case, async: false

  alias Loopyard.Fleet

  defp row(fleet, agent), do: Enum.find(fleet.agents, &(&1.agent.id == agent.id))
  defp on(fleet, account), do: Enum.find(fleet.accounts, &(&1.account.id == account.id))

  test "seven consecutive 24-hour bars and the preceding week share a single boundary" do
    day = 86_400_000
    now = Loopyard.now()
    turn = fn at, n -> %{at: at, usd: n / 10, tokens: n} end

    turns = [
      turn.(now - 14 * day, 1),
      %{at: now - 7 * day - 1, tokens: 2, usd: 0, price: :unknown},
      turn.(now - 7 * day, 3),
      turn.(now - 6 * day, 4),
      turn.(now - 1, 5),
      turn.(now, 6),
      turn.(now + 1, 7),
      turn.(nil, 8)
    ]

    bars = Fleet.trend(turns, now)
    assert Enum.map(bars, & &1.at) == Enum.map(7..1//-1, &(now - &1 * day))
    assert Enum.map(bars, & &1.tokens) == [3, 4, 0, 0, 0, 0, 11]
    assert_in_delta Enum.sum(Enum.map(bars, & &1.usd)), 1.8, 1.0e-9
    assert %{tokens: 3, usd: 0.1, unpriced: 2} = Fleet.previous_week(turns, now)
    assert Fleet.previous_week(tl(turns), now) == nil
  end

  # What a runner says about a process every few seconds.
  defp report(ctx, agent, fields) do
    now = System.system_time(:second)

    proc =
      Map.merge(
        %{
          "id" => Agents.proc_id(Agents.get(agent.id)),
          "os_pid" => 4242,
          "exited" => false,
          "started_at" => now - 90,
          "last_output_at" => now - 5,
          "children" => 2,
          "rss_kb" => 204_800
        },
        fields
      )

    Machines.vitals(ctx.machine.id, %{"load" => [1.0], "procs" => [proc]})
    eventually(fn -> row(Fleet.snapshot(), agent).proc == proc end, "the runner's report")
  end

  test "an agent shows with its process, its model, its account and what it spent", ctx do
    agent = agent(ctx, %{"name" => "billing"})

    assert %{health: :none, proc: nil, status: %{phase: :idle}, spent: %{day: day}} =
             row(Fleet.snapshot(), agent)

    assert day == 0

    :ok = Agents.send_message(agent.id, "hello")
    eventually(fn -> phase(agent.id) == :ready end, "the turn ending")
    # Up, as far as its own record goes, before any runner has reported on it.
    assert %{health: :unreported, proc: nil} = row(Fleet.snapshot(), agent)
    report(ctx, agent, %{})

    fleet = Fleet.snapshot()

    assert %{health: :ok, proc: %{"os_pid" => 4242, "rss_kb" => 204_800}, model: "fake-model"} =
             mine = row(fleet, agent)

    assert_in_delta mine.spent.day, 0.01, 1.0e-9
    assert_in_delta mine.spent.hour, 0.01, 1.0e-9
    assert mine.spent.tokens == 105

    # It ran on account a, so that is where the spending is counted.
    assert %{agents: 1, spent: %{day: on_a}} = on(fleet, ctx.a)
    assert_in_delta on_a, 0.01, 1.0e-9
    assert %{agents: 0, working: 0, spent: %{day: on_b}} = on(fleet, ctx.b)
    assert on_b == 0
    assert_in_delta fleet.spent.day, Enum.sum(for(a <- fleet.agents, do: a.spent.day)), 1.0e-9
  end

  test "a process that is working and has printed nothing for a long time is said to be quiet",
       ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "slow build")
    eventually(fn -> phase(agent.id) == :working end, "the turn starting")

    report(ctx, agent, %{})
    assert %{health: :ok} = row(Fleet.snapshot(), agent)

    report(ctx, agent, %{"last_output_at" => System.system_time(:second) - 1_200})
    assert %{health: {:quiet, quiet}, status: %{phase: :working}} = row(Fleet.snapshot(), agent)
    assert quiet >= 1_200

    assert %{working: 1} = on(Fleet.snapshot(), ctx.a)
  end

  test "an agent whose machine is gone is said to be offline", ctx do
    agent = agent(ctx)
    stop_supervised!(LoopyardRunner.Link)
    eventually(fn -> not Machines.attached?(ctx.machine.id) end, "the machine detaching")

    assert %{health: :offline, proc: nil} = row(Fleet.snapshot(), agent)
  end

  describe "whether another account is needed" do
    defp account(name, state, agents \\ 0, resets_at \\ nil),
      do: %{
        account: %Loopyard.Account{id: name, name: name, limits: %{"resetsAt" => resets_at}},
        state: state,
        agents: agents
      }

    test "the first account is always needed" do
      assert Fleet.advice([]) == :first
    end

    test "nothing is said while an account has room" do
      assert Fleet.advice([account("a", :low), account("b", :ok)]) == :none
      assert Fleet.advice([account("a", :unknown)]) == :none
      # An account that is out with nobody on it is nobody's problem.
      assert Fleet.advice([account("a", :out), account("b", :ok)]) == :none
    end

    test "every account at its limit: add one, or wait for the first to reset" do
      rows = [account("a", :out, 2, 2_000), account("b", :out, 0, 1_000)]
      assert Fleet.advice(rows) == {:all_out, 1_000}
    end

    test "every usable account running low: add one before agents stop" do
      assert Fleet.advice([account("a", :low), account("b", :out)]) == :all_low
    end

    test "agents on an account that is out are pointed at one with room" do
      out = account("a", :out, 2)
      roomy = account("b", :ok)
      assert Fleet.advice([out, account("c", :low), roomy]) == {:stranded, [out], roomy}
    end
  end

  test "the last day hour by hour: each turn in its hour, oldest first, nothing older" do
    now = 100 * 3_600_000
    hour = 3_600_000

    turns = [
      %{at: now - 30 * hour, usd: 9.0},
      %{at: now - 23 * hour - 1, usd: 1.0},
      %{at: now - 10, usd: 2.0},
      %{at: now - 20, usd: 0.5}
    ]

    hours = Loopyard.Fleet.hourly(turns, now)
    assert length(hours) == 24
    assert hd(hours) == 1.0
    assert List.last(hours) == 2.5
    assert Enum.sum(hours) == 3.5
  end
end
