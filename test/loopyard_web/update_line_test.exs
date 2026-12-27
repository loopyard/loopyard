defmodule LoopyardWeb.UpdateLineTest do
  # Each line a machine can show for being up to date, and the pass's one
  # line: the words alone, from made-up standings.
  use ExUnit.Case, async: true

  alias Loopyard.Pass
  alias LoopyardWeb.UpdateLine

  @now 1_800_000_000

  defp m(id \\ "a", name \\ "Mac mini"), do: %{machine: %{id: id, name: name}}

  defp standing(behind \\ [], opts \\ []) do
    %{
      look: %{
        attached: Keyword.get(opts, :attached, true),
        behind: behind,
        back: opts[:back],
        software: nil,
        agents: []
      },
      since: opts[:since],
      draining: Keyword.get(opts, :draining, 0),
      finishing: Keyword.get(opts, :finishing, 0)
    }
  end

  defp at(step, order \\ ~w(a b c)) do
    {pass, {:drain, "a"}} = Pass.next(Pass.new(order, now: @now), fn _ -> :behind end, @now)

    case step do
      :draining -> pass
      :switching -> Pass.switching(pass, "a")
      :picking_up -> pass |> Pass.switching("a") |> Pass.proved("a")
    end
  end

  defp words(standing, pass \\ nil, software \\ nil),
    do: UpdateLine.words(standing, pass, software, m(), @now)

  test "up to date: one grey line, nothing to press" do
    assert %{line: "Up to date", tone: nil, action: nil} = words(standing())
  end

  test "behind: what, and for how long, with Update to press" do
    assert %{line: "Behind: Claude Code 2.1.355", action: {"update", "Update"}, tone: nil} =
             words(standing(["Claude Code 2.1.355"], since: @now - 30))

    assert words(standing(["Loopyard 2.0.9", "Claude Code 2.1.355"], since: @now - 600)).line ==
             "Behind: Loopyard 2.0.9, Claude Code 2.1.355, for 10 minutes"

    assert words(standing(["Codex 0.9.4"], since: @now - 3 * 3_600)).line ==
             "Behind: Codex 0.9.4, for 3 hours"

    assert words(standing(["Codex 0.9.4"], since: @now - 2 * 86_400)).line ==
             "Behind: Codex 0.9.4, for 2 days"

    assert words(standing(["Codex 0.9.4"])).confirm ==
             "Update Mac mini? No agent there is stopped."
  end

  defp stop(name, work \\ []),
    do: %{id: name, name: name, why: "w", phase: :ready, waiting: false, work: work}

  test "before it is confirmed: whom it stops, what they have running and for how long" do
    going = [
      %{name: "Look around", agent: true, at: (@now - 720) * 1000},
      %{name: "npm run dev", agent: false, at: (@now - 7_200) * 1000}
    ]

    plan = %{
      software: nil,
      cut: 0,
      stops: [stop("api", going)],
      stays: [stop("docs"), stop("web")]
    }

    entry = Map.put(standing(["Claude Code 2.1.355"]), :plan, plan)

    assert words(entry).confirm ==
             "Update Mac mini? It stops api, with its sub-agent “Look around”, running for 12 min " <>
               "and command “npm run dev”, running for 2 h. It carries on after. 2 others go on."

    assert UpdateLine.stops_words(%{stops: [], stays: [stop("a")]}, @now) ==
             "No agent is stopped: the 1 running there goes on."

    assert UpdateLine.stops_words(
             %{software: nil, cut: 0, stops: [stop("a"), stop("b")], stays: []},
             @now
           ) == "It stops 2 agents, which carry on after: a; b."

    # A machine that has just linked has not said which its keepers hold.
    unheard = %{software: "Loopyard 2", cut: nil, stops: [stop("a")], stays: []}

    assert UpdateLine.stops_words(unheard, @now) =~
             "It has not said yet which of its agents go on"

    all = %{machines: %{"a" => entry, "b" => standing()}}
    said = UpdateLine.update_all_words(all, [m(), m("b", "Laptop")], @now)
    assert said =~ "Update all machines, one at a time?\n\nMac mini: It stops api"
    refute said =~ "Laptop"
  end

  test "behind: what it waits on, in words, and Home's line after a day" do
    line = fn waits ->
      entry = Map.put(standing(["Loopyard 2.0.9"], since: @now - 3 * 3_600), :waits, waits)
      words(entry).line
    end

    behind = "Behind: Loopyard 2.0.9, for 3 hours"
    assert line.(nil) == behind
    assert line.({:cut, 2}) == behind <> ". 2 agents would be cut off"
    assert line.({:cut, 1}) == behind <> ". 1 agent would be cut off"
    assert line.({:after, "Mac mini"}) == behind <> ". Waiting for its turn after Mac mini"
    assert line.({:answer, "api"}) == behind <> ". api waits for an answer first"
    assert line.({:turn, ["api"]}) == behind <> ". Waiting for api to finish its turn"

    work = %{agent: true, at: (@now - 720) * 1000}

    assert line.({:work, "api", work}) ==
             behind <> ". Waiting for a sub-agent of api, running for 12 min"

    entry = &Map.put(standing(["Loopyard 2.0.9"], since: @now - &1), :waits, {:cut, 2})
    long = &UpdateLine.long(%{machines: %{"a" => entry.(&1)}}, [m()], @now)
    assert long.(86_000) == []

    assert [
             %{
               id: "a",
               line:
                 "Mac mini is behind on Loopyard 2.0.9, for 24 hours. 2 agents would be cut off"
             }
           ] =
             long.(86_400)
  end

  test "the software's own waiting line becomes Behind, with the one Update" do
    waiting = %{
      line: "Update ready, waiting for 2 agents",
      tone: nil,
      action: {"now", "Update"},
      confirm: nil,
      detail: nil
    }

    assert %{line: "Behind: Loopyard 2.0.9", action: {"update", "Update"}} =
             words(standing(["Loopyard 2.0.9"]), nil, waiting)
  end

  test "its software on the move says so itself, with nothing to press" do
    taking = %{line: "Updating to 2.0.9 (45%)", tone: nil, action: nil, confirm: nil, detail: nil}

    assert %{line: "Updating to 2.0.9 (45%)", action: nil} =
             words(standing(["Loopyard 2.0.9"]), nil, taking)
  end

  test "while its agents' turns are let finish: said so, with Stop now to skip the wait" do
    assert %{line: "Letting 2 agents finish their turns", action: {"stop_now", "Stop now"}} =
             words(standing(["Loopyard 2.0.9"], draining: 2, finishing: 2), at(:draining))

    assert %{line: "Letting 1 agent finish its turn", action: {"stop_now", "Stop now"}} =
             words(standing(["Loopyard 2.0.9"], draining: 1, finishing: 1), at(:draining))

    # One still finishing, one already asked for its note.
    assert %{line: "Draining 2 agents", action: {"stop_now", "Stop now"}, confirm: nil} =
             words(standing(["Loopyard 2.0.9"], draining: 2, finishing: 1), at(:draining))

    view = fn finishing ->
      %{
        pass: at(:draining),
        machines: %{"a" => standing(["Loopyard 2.0.9"], draining: 2, finishing: finishing)}
      }
    end

    assert UpdateLine.stop_now?(view.(1))
    refute UpdateLine.stop_now?(view.(0))
    refute UpdateLine.stop_now?(%{pass: nil, machines: %{}})
  end

  test "draining, switching, picking up: the machine whose turn it is, and nothing to press" do
    assert %{line: "Draining 2 agents", action: nil, tone: nil} =
             words(standing(["Loopyard 2.0.9"], draining: 2), at(:draining))

    assert words(standing(["Loopyard 2.0.9"], draining: 1), at(:draining)).line ==
             "Draining 1 agent"

    assert words(standing(["Loopyard 2.0.9"]), at(:draining)).line == "Draining its agents"
    assert words(standing(["Loopyard 2.0.9"]), at(:switching)).line == "Switching"

    loading = %{line: "Loading", tone: nil, action: nil, confirm: nil, detail: nil}
    assert words(standing(["Loopyard 2.0.9"]), at(:switching), loading).line == "Loading"

    assert %{line: "Picking up", action: nil} = words(standing([]), at(:picking_up))
  end

  test "another machine waits its turn as it is, with nothing to press meanwhile" do
    assert %{line: "Behind: Loopyard 2.0.9", action: nil} =
             UpdateLine.words(standing(["Loopyard 2.0.9"]), at(:draining), nil, m("b"), @now)
  end

  test "went back: the warn tone, why, and Try again" do
    stopped =
      at(:switching)
      |> Pass.failing("a", "It went back from 2.0.9: it did not start")
      |> Pass.picked_up("a")

    assert %{
             line: "Went back from 2.0.9: it did not start",
             tone: :warn,
             action: {"update", "Try again"}
           } = words(standing(["Loopyard 2.0.9"]), stopped)

    # As its software says it, when it does.
    software = %{
      line: "Went back to 2.0.8 (a1a1a1a1): it did not start",
      tone: :warn,
      action: {"retry", "Try again"},
      confirm: nil,
      detail: nil
    }

    assert %{line: "Went back to 2.0.8 (a1a1a1a1): it did not start", tone: :warn} =
             words(standing(["software 2.0.9"], back: "It went back"), nil, software)
  end

  test "gone back to what the server offers now is at rest, not news" do
    good = String.duplicate("a1", 32)
    bad = String.duplicate("b2", 32)

    kernel = %{
      connected: true,
      about: %{"build" => "k1", "otp" => "28"},
      step: {:rolled_back, bad, good, "it did not start"},
      running: good
    }

    words = &LoopyardWeb.SoftwareLine.words(kernel, nil, &1, "Studio", "Mini")

    # While the bundle it went back from is still the one offered: amber.
    assert %{line: "Went back from 2.0.9 (b2b2b2b2) to a1a1a1a1: it did not start", tone: :warn} =
             words.(%{hash: bad, name: "2.0.9"})

    # A deploy offers the one it runs: found in a real run, where the row
    # went on saying "Went back to" what was by then the right software.
    assert %{line: "Running 2.0.8 (a1a1a1a1)", running: true, tone: nil, action: nil} =
             words.(%{hash: good, name: "2.0.8"})
  end

  test "passed over: why it was, on its line" do
    {pass, _} = Pass.next(Pass.new(~w(a b), now: @now), fn _ -> :behind end, @now)

    assert words(standing(["Loopyard 2.0.9"]), %{
             Pass.pass_over(pass, "a", "waiting")
             | state: :done
           }).line ==
             "Behind: Loopyard 2.0.9. An agent there waits for an answer first"

    assert words(standing(["Loopyard 2.0.9"]), %{Pass.pass_over(pass, "a", "busy") | state: :done}).line ==
             "Behind: Loopyard 2.0.9. Its agents are mid-turn"

    going = %{Pass.pass_over(pass, "a", "away") | at: "b", step: :draining}

    assert words(standing([], attached: false), going).line ==
             "Off, and catches up when it links"
  end

  test "not linked, and no pass: nothing to say" do
    assert words(standing([], attached: false)) == nil
    assert words(nil) == nil
  end

  test "no line has a dash for a pause in it" do
    lines =
      [
        words(standing()),
        words(standing(["Loopyard 2.0.9"], since: @now - 600)),
        words(standing(["Loopyard 2.0.9"], draining: 2), at(:draining)),
        words(standing([]), at(:picking_up))
      ]
      |> Enum.map(& &1.line)

    refute Enum.any?(lines, &(&1 =~ "—" or &1 =~ "–"))
    refute Enum.any?(lines, &(&1 =~ ~r/fleet|cluster|node/i))
  end

  describe "the pass" do
    defp machines, do: [m("a", "Studio"), m("b", "Mac mini"), m("c", "Laptop")]

    defp view(pass, behind) do
      %{
        pass: pass,
        machines:
          Map.new(~w(a b c), &{&1, standing(if(&1 in behind, do: ["Loopyard 2.0.9"], else: []))})
      }
    end

    test "nothing behind: all up to date" do
      assert %{line: "All 3 machines are up to date", tone: nil} =
               UpdateLine.pass_words(view(nil, []), machines())

      assert UpdateLine.pass_words(view(nil, []), [m()]).line == "This machine is up to date"
      refute UpdateLine.update_all?(view(nil, []))
    end

    test "some behind: how many, and Update all machines has something to do" do
      assert UpdateLine.pass_words(view(nil, ~w(b)), machines()).line ==
               "1 of 3 machines is behind"

      assert UpdateLine.pass_words(view(nil, ~w(b c)), machines()).line ==
               "2 of 3 machines are behind"

      assert UpdateLine.update_all?(view(nil, ~w(b)))
    end

    test "going: which machine, and how many are done; nothing to press meanwhile" do
      pass = at(:draining) |> Pass.switching("a") |> Pass.proved("a") |> Pass.picked_up("a")
      {pass, {:drain, "b"}} = Pass.next(pass, fn _ -> :behind end, @now)

      assert %{line: "Updating Mac mini, 1 of 3 done", tone: nil} =
               UpdateLine.pass_words(view(pass, ~w(b c)), machines())

      refute UpdateLine.update_all?(view(pass, ~w(b c)))
    end

    test "stopped: where, why, what stays and what was not touched, in the warn tone" do
      pass = at(:draining) |> Pass.switching("a") |> Pass.proved("a") |> Pass.picked_up("a")
      {pass, {:drain, "b"}} = Pass.next(pass, fn _ -> :behind end, @now)

      pass =
        pass
        |> Pass.failing("b", "It went back from 2.0.9: it did not start.")
        |> Pass.picked_up("b")

      assert %{
               line:
                 "Stopped at Mac mini: It went back from 2.0.9: it did not start. " <>
                   "1 of 3 up to date; the rest were not touched",
               tone: :warn
             } = UpdateLine.pass_words(view(pass, ~w(b c)), machines())

      # By hand again is there to press.
      assert UpdateLine.update_all?(view(pass, ~w(b c)))

      # Brought up to date another way since, or removed: no longer news.
      assert %{line: "1 of 3 machines is behind", tone: nil} =
               UpdateLine.pass_words(view(pass, ~w(c)), machines())

      assert %{line: "All 2 machines are up to date", tone: nil} =
               UpdateLine.pass_words(view(pass, []), [m("a", "Studio"), m("c", "Laptop")])
    end
  end
end
