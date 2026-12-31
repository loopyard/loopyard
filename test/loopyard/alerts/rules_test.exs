defmodule Loopyard.Alerts.RulesTest do
  # Each rule alone, given how things stand as a map.
  use ExUnit.Case, async: true

  alias Loopyard.{Account, Agent, Alerts}
  alias Loopyard.Alerts.{Rules, World}

  @now 1_800_000_000_000
  @min 60_000

  defp agent(id, status, more \\ %{}) do
    %{
      agent:
        struct!(
          Agent,
          Map.merge(%{id: id, name: "Agent " <> id, account_id: "work", machine_id: "mac"}, more)
        ),
      status:
        Map.merge(
          %{
            phase: :ready,
            asks: [],
            online: true,
            trouble: nil,
            limited: nil,
            queued: 0,
            agents: 0,
            commands: 0
          },
          status
        )
    }
  end

  defp world(agents, more \\ %{}) do
    struct!(
      World,
      Map.merge(
        %{
          now: @now,
          agents: agents,
          accounts: %{"work" => %Account{id: "work", name: "Work"}},
          machines: %{"mac" => %{name: "Mac Studio", vitals: nil}}
        },
        more
      )
    )
  end

  test "every kind has a name of its own, and words for a person choosing" do
    kinds = Enum.map(Alerts.rules(), & &1.kind())
    assert kinds == Enum.uniq(kinds)
    for rule <- Alerts.rules(), do: assert(rule.label() != "" and rule.about() =~ ~r/\.$/)
  end

  test "all well: nobody is told anything" do
    working = agent("b", %{phase: :working, since: @now - 30 * @min})
    for rule <- Alerts.rules(), do: assert(rule.open(world([agent("a", %{}), working])) == [])
  end

  test "an agent whose process is not up says nothing" do
    bare = %{agent("a", %{}) | status: %{phase: :idle, waiting: false, online: true, queued: 0}}
    for rule <- Alerts.rules(), do: assert(rule.open(world([bare])) == [])
  end

  test "a question: its own words, one alert, another question another" do
    ask = %{id: "q1", text: "Which color?"}
    [alert] = Rules.NeedsAnswer.open(world([agent("a", %{asks: [ask]})]))
    assert %{title: "Agent a", text: "Which color?", path: "/agents/a", agents: ["a"]} = alert

    [both] =
      Rules.NeedsAnswer.open(world([agent("a", %{asks: [ask, %{id: "q2", text: "Two?"}]})]))

    assert both.key == alert.key and both.text == "Which color? (and 1 more)"

    [next] = Rules.NeedsAnswer.open(world([agent("a", %{asks: [%{id: "q2", text: "Two?"}]})]))
    refute next.key == alert.key
  end

  test "an account signed out is one alert, whatever it stopped" do
    out = %{"work" => %Account{id: "work", name: "Work", check: %{"ok" => false}}}
    stopped = &agent(&1, %{phase: :idle, trouble: "Can't sign in"})
    resting = agent("c", %{})

    assert [%{title: "Work is signed out", agents: ["a", "b"], text: text}] =
             Rules.SignedOut.open(
               world([stopped.("a"), stopped.("b"), resting], %{accounts: out})
             )

    assert text =~ "Agent a and Agent b stopped"
    # Nothing stopped by it: nothing to tell.
    assert Rules.SignedOut.open(world([resting], %{accounts: out})) == []
    # And it is not also an error.
    assert Rules.Stuck.open(world([stopped.("a")])) == []
  end

  test "an error, once it has come to a stop on it" do
    assert [%{text: "Stopped on an error. Open it to try again."}] =
             Rules.Stuck.open(world([agent("a", %{trouble: "Stopped on an error"})]))

    for going <- [%{phase: :working}, %{agents: 1}, %{commands: 1}, %{online: false}] do
      status = Map.merge(%{trouble: "Stopped on an error"}, going)
      assert Rules.Stuck.open(world([agent("a", status)])) == []
    end
  end

  test "a limit is told only when another account of the same kind has room" do
    limited = agent("a", %{limited: %{text: "You've hit your weekly limit", resets: nil}})
    home = %Account{id: "home", name: "Home"}
    at = fn used -> %{"unifiedWindows" => %{"seven_day" => %{"utilization" => used}}} end

    open = fn others ->
      accounts =
        Map.new([%Account{id: "work", name: "Work"} | others], &{&1.id, &1})

      Rules.LimitElsewhere.open(world([limited], %{accounts: accounts}))
    end

    assert open.([]) == []
    assert open.([%{home | kind: "codex"}]) == []
    assert open.([%{home | check: %{"ok" => false}}]) == []
    assert open.([%{home | limits: at.(0.95)}]) == []

    assert [%{title: "Work is at its limit", path: "/agents/a/account", text: text}] =
             open.([%{home | limits: at.(0.4)}])

    assert text =~ "Home has room"
  end

  test "a machine offline matters when work on it was cut off" do
    cut = agent("a", %{online: false, phase: :working})
    idle = agent("b", %{online: false})

    assert [%{title: "Mac Studio is offline", agents: ["a"]}] =
             Rules.MachineOffline.open(world([cut, idle]))

    assert Rules.MachineOffline.open(world([idle])) == []
  end

  test "a disk with little left" do
    vitals = fn free -> %{disk_total_kb: 1_000 * 1_048_576, disk_free_kb: free * 1_048_576} end
    at = fn free -> %{machines: %{"mac" => %{name: "Mac Studio", vitals: vitals.(free)}}} end

    assert [%{text: "12 GB left." <> _, path: "/machines/mac/disk"}] =
             Rules.DiskFull.open(world([agent("a", %{})], at.(12)))

    assert Rules.DiskFull.open(world([agent("a", %{})], at.(40))) == []
    assert Rules.DiskFull.open(world([], at.(12))) == []
  end

  test "finished: long enough, a while ago at most, and nothing else to say" do
    run = fn minutes, ago ->
      ended = @now - ago * @min
      %{runs: %{"a" => %{since: ended - minutes * @min, ended: ended}}}
    end

    done = agent("a", %{})

    assert [%{text: "Finished after 12 minutes."}] =
             Rules.Finished.open(world([done], run.(12, 1)))

    assert [%{text: "Finished after 2h 5m."}] = Rules.Finished.open(world([done], run.(125, 1)))
    assert Rules.Finished.open(world([done], run.(9, 1))) == []
    assert Rules.Finished.open(world([done], run.(12, 61))) == []

    for status <- [%{trouble: "Stopped on an error"}, %{asks: [%{id: "q", text: "?"}]}] do
      assert Rules.Finished.open(world([agent("a", status)], run.(12, 1))) == []
    end
  end

  test "a run lasts through short stops, and through what is not known" do
    working = %{phase: :working, asks: [], since: 1_000, agents: 0}
    ready = %{phase: :ready, asks: [], agents: 0}

    run = World.run(nil, working, 5_000)
    assert run == %{since: 1_000, ended: nil}
    run = World.run(run, ready, 50_000)
    assert run == %{since: 1_000, ended: 50_000}
    # On again within the minute, with a later turn: the same run.
    assert World.run(run, %{working | since: 90_000}, 90_000) == %{since: 1_000, ended: nil}
    assert World.run(run, %{working | since: 200_000}, 200_000) == %{since: 200_000, ended: nil}
    # A sub-agent left going is work; a command left running is not.
    assert %{ended: nil} = World.run(run, %{ready | agents: 1}, 60_000)
    assert World.run(run, Map.put(ready, :commands, 1), 60_000) == run
    # Its machine is away, or its process not up.
    assert World.run(run, %{phase: :idle, online: false, asks: []}, 60_000) == run
    assert World.run(run, %{phase: :idle}, 60_000) == run
  end
end
