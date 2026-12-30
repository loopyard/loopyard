defmodule Loopyard.UpdatesTest do
  # The pass as `Loopyard.Updates` runs it, over machines that are only
  # stand-ins (`Fake`): what it asks of each, in which order, where it
  # stops, and what it does after this server is started again mid-pass.
  # The steps themselves are tested with real agents in
  # `updates_machine_test.exs`.
  use ExUnit.Case, async: false

  alias Loopyard.{Pass, Updates}

  defmodule Fake do
    @moduledoc false
    # Machines as a map kept in an Agent: id => %{attached, behind, back,
    # drained, proof, quiet, busy}. Every call is told to the test.
    def start(machines) do
      {:ok, pid} =
        Agent.start_link(fn -> %{machines: machines, test: nil, offer: "one"} end,
          name: __MODULE__
        )

      pid
    end

    # What the server offers its machines' runners: another after a deploy.
    def offer_key, do: Agent.get(__MODULE__, & &1.offer)
    def deploy(key), do: Agent.update(__MODULE__, &%{&1 | offer: key})
    def ready?(id), do: get(id)[:ready] != false
    def waits?(id), do: get(id)[:waits] == true

    def live(id) do
      said({:live, id})
      %{at: 0, agents: []}
    end

    def rolled(id, _live), do: proof(id)

    def set(id, changes),
      do: Agent.update(__MODULE__, &update_in(&1.machines[id], fn m -> Map.merge(m, changes) end))

    def watch(test), do: Agent.update(__MODULE__, &%{&1 | test: test})
    defp get(id), do: Agent.get(__MODULE__, & &1.machines[id])

    defp said(what),
      do: with(pid when is_pid(pid) <- Agent.get(__MODULE__, & &1.test), do: send(pid, what))

    def order, do: Agent.get(__MODULE__, &(&1.machines |> Map.keys() |> Enum.sort()))
    def name(id), do: "Machine " <> id

    def look(id) do
      m = get(id)

      %{
        attached: m.attached,
        software: if(m.behind != [], do: %{to: hd(m.behind), back: m[:back]}),
        agents: [],
        behind: m.behind,
        back: m[:back]
      }
    end

    def drain(id, mode) do
      said({:drain, id, mode})

      cond do
        mode == :quiet and get(id)[:busy] -> {:pass_over, "busy"}
        mode == :roll and not ready?(id) -> {:pass_over, "waiting"}
        true -> get(id)[:drain] || :ok
      end
    end

    def draining(id), do: if(get(id)[:drained] == false, do: 2, else: 0)

    def finishing(id),
      do: if(get(id)[:drained] == false and get(id)[:hurried] != true, do: 2, else: 0)

    def hurry(id) do
      said({:hurry, id})
      set(id, %{hurried: true})
    end

    def drained?(id), do: get(id)[:drained] != false
    def quiet?(id), do: not (get(id)[:busy] == true)
    def heard?(id), do: get(id)[:heard] != false
    def work(id), do: get(id)[:work] || []
    def waits_on(id), do: get(id)[:waits_on]
    def settled(_id), do: %{"x" => "noted"}

    # One agent it stops, one that goes on, where the test says so.
    def plan(id) do
      stops =
        for name <- get(id)[:stops] || [] do
          why = "an update of Claude Code to 9"
          %{id: name, name: name, why: why, phase: :ready, waiting: false, work: []}
        end

      stays = for name <- get(id)[:stays] || [], do: %{id: name, name: name, why: "it is on it"}
      %{software: nil, stops: stops, stays: stays, idle: [], cut: 0, answer: nil}
    end

    def switch(id, by) do
      said({:switch, id, by})
      # It takes what waits, unless told to fail.
      case get(id)[:proof] do
        nil -> set(id, %{behind: []})
        _ -> :ok
      end

      if get(id)[:retried], do: :retried, else: :ok
    end

    def proof(id), do: get(id)[:proof] || if(get(id).behind == [], do: :proven, else: :waiting)

    def pick_up(id), do: said({:pick_up, id})
    def picked_up?(id), do: get(id)[:picked_up] != false
    def release(except), do: said({:release, except})
  end

  defp machine(behind \\ ["Loopyard 2"]), do: %{attached: true, behind: behind}

  setup do
    file = Path.join(System.tmp_dir!(), "ly-updates-#{System.unique_integer([:positive])}.json")
    on_exit(fn -> File.rm(file) end)
    {:ok, kept: file}
  end

  defp start(ctx, machines, opts \\ []) do
    if Process.whereis(Fake), do: Agent.stop(Fake)
    Fake.start(machines)
    Fake.watch(self())
    name = :"updates_#{System.unique_integer([:positive])}"

    start_supervised!(
      {Updates,
       [name: name, steps: Fake, file: ctx.kept, topic: "updates-test", tick_ms: 50, first_ms: 20] ++
         opts},
      id: name
    )

    name
  end

  defp pass(name), do: Updates.view(name).pass

  defp flush do
    receive do
      _ -> flush()
    after
      0 -> :ok
    end
  end

  defp until(fun, what, tries \\ 200) do
    cond do
      value = fun.() -> value
      tries == 0 -> flunk("#{what} never became true")
      true -> Process.sleep(20) && until(fun, what, tries - 1)
    end
  end

  test "Update all machines takes them one by one, in order, each drained, switched and picked up",
       ctx do
    name = start(ctx, %{"a" => machine(), "b" => machine(), "c" => machine()})
    assert :ok = Updates.update_all(name)
    until(fn -> pass(name).state == :done end, "the pass being done")

    assert_received {:drain, "a", :hand}
    assert_received {:switch, "a", :hand}
    assert_received {:pick_up, "a"}
    assert_received {:drain, "b", :hand}
    assert_received {:switch, "b", :hand}
    assert_received {:pick_up, "b"}
    assert_received {:drain, "c", :hand}
    assert_received {:switch, "c", :hand}
    assert_received {:pick_up, "c"}
    assert pass(name).moved == ~w(a b c)
  end

  test "a machine is not switched before its agents are held, nor the next begun before it proved",
       ctx do
    name =
      start(ctx, %{
        "a" => Map.merge(machine(), %{drained: false, proof: :waiting}),
        "b" => machine()
      })

    :ok = Updates.update_all(name)
    assert :going = Updates.update_all(name)
    assert_receive {:drain, "a", :hand}
    Process.sleep(200)
    refute_received {:switch, "a", _}
    assert %{at: "a", step: :draining} = pass(name)
    assert Updates.view(name).machines["a"].draining == 2

    # Stop now reaches the machine being drained, and only while it is.
    assert Updates.view(name).machines["a"].finishing == 2
    assert Updates.view(name).machines["b"].finishing == 0
    :ok = Updates.stop_now(name)
    assert_receive {:hurry, "a"}
    assert Updates.view(name).machines["a"].finishing == 0
    refute_received {:hurry, "b"}

    Fake.set("a", %{drained: true})
    assert_receive {:switch, "a", :hand}, 2_000
    Process.sleep(200)
    assert %{at: "a", step: :switching} = pass(name)
    refute_received {:drain, "b", _}

    Fake.set("a", %{proof: nil, behind: [], picked_up: false})
    assert_receive {:pick_up, "a"}, 2_000
    Process.sleep(200)
    assert %{at: "a", step: :picking_up} = pass(name)
    refute_received {:drain, "b", _}

    Fake.set("a", %{picked_up: true})
    assert_receive {:drain, "b", :hand}, 2_000
    until(fn -> pass(name).state == :done end, "the pass being done")
  end

  test "three machines, the second fails: the first stays moved, the third is never drained",
       ctx do
    name =
      start(ctx, %{
        "a" => machine(),
        "b" => Map.put(machine(), :proof, {:failed, "It went back from 2: it did not start."}),
        "c" => machine()
      })

    :ok = Updates.update_all(name)
    until(fn -> pass(name).state == :stopped end, "the pass stopping")

    p = pass(name)
    assert p.moved == ~w(a)
    assert p.stopped == %{machine: "b", why: "It went back from 2: it did not start."}
    # Its agents were picked up again all the same.
    assert_received {:drain, "b", :hand}
    assert_received {:pick_up, "b"}
    assert_received {:release, nil}
    refute_received {:drain, "c", _}
    refute_received {:switch, "c", _}

    # And it stays stopped: nothing more happens by itself.
    Process.sleep(300)
    refute_received {:drain, "c", _}
    assert pass(name).state == :stopped

    # By hand again goes on from the top: the first is up to date already.
    Fake.set("b", %{proof: nil})
    :ok = Updates.update_all(name)
    until(fn -> pass(name).state == :done end, "the second pass being done")
    assert pass(name).moved == ~w(a b c)
  end

  test "after Try again, having gone back before is not a failure until it has tried", ctx do
    Application.put_env(:loopyard, :update_retry_grace_ms, 2_000)
    on_exit(fn -> Application.delete_env(:loopyard, :update_retry_grace_ms) end)
    went_back = {:failed, "It went back from 2: it did not start."}
    name = start(ctx, %{"a" => Map.merge(machine(), %{proof: went_back, retried: true})})

    :ok = Updates.update(name, "a")
    assert_receive {:switch, "a", :hand}, 2_000
    Process.sleep(300)
    assert %{state: :going, step: :switching} = pass(name)

    # It tried, and this time it took.
    Fake.set("a", %{proof: nil, behind: []})
    until(fn -> pass(name).state == :done end, "the pass being done")

    # One that goes back again after its time is a failure.
    Fake.set("a", %{proof: went_back, behind: ["Loopyard 2"]})
    :ok = Updates.update(name, "a")
    until(fn -> pass(name).state == :stopped end, "the pass stopping", 400)
  end

  test "a machine that does not come back in time stops the pass", ctx do
    Application.put_env(:loopyard, :update_switch_ms, 0)
    on_exit(fn -> Application.delete_env(:loopyard, :update_switch_ms) end)
    name = start(ctx, %{"a" => Map.put(machine(), :proof, :waiting), "b" => machine()})
    :ok = Updates.update_all(name)
    until(fn -> pass(name).state == :stopped end, "the pass stopping")
    assert pass(name).stopped.why =~ "did not come back"
    assert_received {:pick_up, "a"}
    refute_received {:drain, "b", _}
  end

  test "a machine that is not linked is passed over, and catches up when it links", ctx do
    name =
      start(ctx, %{"a" => machine(), "b" => %{attached: false, behind: []}, "c" => machine()})

    :ok = Updates.update_all(name)
    until(fn -> pass(name).state == :done end, "the pass being done")
    assert pass(name).moved == ~w(a c)
    assert pass(name).passed == %{"b" => "away"}
    refute_received {:drain, "b", _}

    # By itself, not as if somebody had just pressed: its agents were not in
    # what was confirmed, so nobody there is stopped mid-turn, also when
    # this server was started again in between.
    stop_supervised!(name)
    away = %{attached: false, behind: []}
    name = start(ctx, %{"a" => machine([]), "b" => away, "c" => machine([])})
    Fake.set("b", %{attached: true, behind: ["Loopyard 2"], busy: true})
    Process.sleep(300)
    refute_received {:drain, "b", _}
    Fake.set("b", %{busy: false})
    assert_receive {:drain, "b", :quiet}, 2_000

    until(
      fn -> match?(%{state: :done, moved: ["b"], by: :itself}, pass(name)) end,
      "it catching up"
    )
  end

  test "whom a machine that has just linked would stop is not known: it is waited for", ctx do
    name = start(ctx, %{"a" => Map.put(machine(), :heard, false)})
    :ok = Updates.update_all(name)
    Process.sleep(300)
    refute_received {:drain, "a", _}
    assert %{at: "a", step: :draining} = pass(name)
    Fake.set("a", %{heard: true})
    assert_receive {:drain, "a", :hand}, 2_000
    until(fn -> pass(name).state == :done end, "the pass being done")
  end

  test "a machine that has what it is to take and waits for its agents is told to switch", ctx do
    waiting = Map.merge(machine(), %{proof: :waiting, waits: true})
    name = start(ctx, %{"a" => waiting})
    :ok = Updates.update_all(name)
    assert_receive {:switch, "a", :hand}, 2_000
    assert_receive {:switch, "a", :itself}, 2_000
    Fake.set("a", %{proof: nil, behind: []})
    until(fn -> pass(name).state == :done end, "the pass being done")
  end

  describe "work in the background" do
    setup do
      Application.put_env(:loopyard, :update_after_ms, 0)
      Application.put_env(:loopyard, :update_work_ms, 2_000)

      on_exit(fn ->
        Application.delete_env(:loopyard, :update_after_ms)
        Application.delete_env(:loopyard, :update_work_ms)
      end)

      {:ok, busy: Map.put(machine(), :work, [%{name: "Look around", agent: true, at: 1}])}
    end

    test "an update by itself waits for it to end", ctx do
      Application.put_env(:loopyard, :update_work_ms, 60_000)
      name = start(ctx, %{"a" => ctx.busy})
      Process.sleep(500)
      refute_received {:drain, _, _}
      assert pass(name) == nil
      Fake.set("a", %{work: []})
      assert_receive {:drain, "a", :quiet}, 2_000
    end

    test "but only for so long, counted on through a restart of this server", ctx do
      name = start(ctx, %{"a" => ctx.busy})
      Process.sleep(500)
      refute_received {:drain, _, _}
      stop_supervised!(name)
      Process.sleep(1_500)
      start(ctx, %{"a" => ctx.busy})
      assert_receive {:drain, "a", :quiet}, 1_000
    end

    test "one by hand does not wait", ctx do
      Application.put_env(:loopyard, :update_after_ms, 86_400_000)
      name = start(ctx, %{"a" => ctx.busy})
      :ok = Updates.update(name, "a")
      assert_receive {:drain, "a", :hand}, 1_000
    end
  end

  describe "the history" do
    import ExUnit.CaptureLog

    # The test config says only warnings.
    setup do
      was = Logger.level()
      Logger.configure(level: :info)
      on_exit(fn -> Logger.configure(level: was) end)
    end

    test "every step, who pressed, and each agent stopped or not and why; kept on disk", ctx do
      stops = %{stops: ["x"], stays: ["y"]}

      log =
        capture_log(fn ->
          name =
            start(ctx, %{
              "a" => Map.merge(machine(), stops),
              "b" => %{attached: false, behind: []}
            })

          :ok = Updates.update_all(name, "Ana")
          until(fn -> pass(name).state == :done end, "the pass being done")
          send(self(), {:name, name})
        end)

      assert_received {:name, name}

      assert [%{"by" => "hand", "who" => "Ana", "result" => "done"} = pass] =
               Updates.history(name, "a", 5)

      assert is_integer(pass["at"]) and is_integer(pass["until"])
      assert ["pick_up", "switch", "drain"] = Enum.map(pass["steps"], & &1["step"])

      for step <- pass["steps"] do
        assert %{"result" => "done", "at" => at, "until" => until} = step
        assert is_integer(at) and until >= at
      end

      assert [
               %{
                 "name" => "x",
                 "stopped" => true,
                 "why" => "an update of Claude Code to 9",
                 "how" => "noted"
               },
               %{"name" => "y", "stopped" => false, "why" => "it is on it"}
             ] = List.last(pass["steps"])["agents"]

      assert [%{"steps" => [%{"step" => "skip", "result" => "away"}]}] =
               Updates.history(name, "b", 5)

      # One line for each step, and one for each end of the pass.
      lines = log |> String.split("\n") |> Enum.filter(&(&1 =~ "updates: "))

      assert Enum.count(lines, &(&1 =~ "a pass begins, pressed by Ana: Machine a, Machine b")) ==
               1

      assert [drain] = Enum.filter(lines, &(&1 =~ "Machine a: drain, done in"))

      assert drain =~
               "stopped x for an update of Claude Code to 9 (it left a note); not stopped: y"

      assert Enum.count(lines, &(&1 =~ "Machine a: switch to Loopyard 2, done in")) == 1
      assert Enum.count(lines, &(&1 =~ "Machine a: pick up, done in")) == 1
      assert Enum.count(lines, &(&1 =~ "the pass is over: done")) == 1

      stop_supervised!(name)
      name = start(ctx, %{"a" => machine([])})
      assert [^pass] = Updates.history(name, "a", 5)
    end

    # Found with the real CLIs: the version was on the machine already and
    # only its agents were on the old one, so once they were stopped it was
    # behind on nothing, and the history could not name what it took.
    test "what it took is named, also where only its agents were behind", ctx do
      behind = machine(["Loopyard 2", "Claude Code 9"])
      name = start(ctx, %{"a" => Map.merge(behind, %{drained: false})})
      :ok = Updates.update(name, "a", "Ana")
      assert_receive {:drain, "a", :hand}
      # Seen to be behind on the newer one before its agents are drained: a
      # look taken just before both would switch it to the older.
      Fake.set("a", %{behind: ["Loopyard 3"]})

      until(
        fn -> Updates.view(name).machines["a"].look.behind == ["Loopyard 3"] end,
        "the newer one seen"
      )

      Fake.set("a", %{drained: true})
      until(fn -> pass(name).state == :done end, "the pass being done")

      # It is behind on Loopyard 3 still, so another pass may have begun
      # by now: this one is the oldest.
      %{"steps" => steps} = name |> Updates.history("a", 5) |> List.last()

      assert %{"to" => "Loopyard 3, Claude Code 9"} =
               Enum.find(steps, &(&1["step"] == "switch"))
    end

    test "a pass that stopped says where and why", ctx do
      name = start(ctx, %{"a" => Map.put(machine(), :proof, {:failed, "It does not run."})})
      :ok = Updates.update(name, "a", "Ana")
      until(fn -> pass(name).state == :stopped end, "the pass stopping")

      assert [%{"result" => "stopped", "why" => "It does not run."} = pass] =
               Updates.history(name, "a", 5)

      assert %{"result" => "failed"} = Enum.find(pass["steps"], &(&1["step"] == "switch"))
    end

    test "is bounded, and a pass that only passed machines over again is said once" do
      alias Loopyard.Updates.History

      one = fn history, at, skip? ->
        {history, _} = History.begin(history, :itself, nil, ["A"], at)

        {history, _} =
          if skip?,
            do: History.skip(history, "a", "busy", at, %{"name" => "A"}),
            else: History.step(history, "a", "drain", at)

        {history, _} = History.finish(history, "done", nil, at + 1)
        history
      end

      assert length(Enum.reduce(1..80, [], &one.(&2, &1, false))) == 50
      assert [%{"at" => 1, "until" => 81}] = Enum.reduce(1..80, [], &one.(&2, &1, true))
    end
  end

  test "what a machine that is behind waits on, and one behind for a day said once", ctx do
    import ExUnit.CaptureLog
    was = Logger.level()
    Logger.configure(level: :info)
    Application.put_env(:loopyard, :update_after_ms, 1_000)

    on_exit(fn ->
      Logger.configure(level: was)
      Application.delete_env(:loopyard, :update_after_ms)
    end)

    machines = %{
      "a" => Map.merge(machine(), %{proof: :waiting}),
      "b" => machine(),
      "c" => Map.merge(machine(), %{busy: true, waits_on: {:cut, 2}})
    }

    log =
      capture_log(fn ->
        name = start(ctx, Map.take(machines, ["c"]))
        assert Updates.view(name).machines["c"].waits == {:cut, 2}
        Process.sleep(2_500)
      end)

    assert length(String.split(log, "Machine c has been behind for a day")) == 2

    name = start(%{ctx | kept: ctx.kept <> "-2"}, machines)
    :ok = Updates.update_all(name)
    until(fn -> match?(%{at: "a", step: :switching}, pass(name)) end, "the first switching")
    view = Updates.view(name).machines
    assert view["a"].waits == nil
    assert view["b"].waits == {:after, "Machine a"}
  end

  test "a machine already up to date is not touched; one machine by hand is only that one", ctx do
    name = start(ctx, %{"a" => machine([]), "b" => machine(), "c" => machine()})
    :ok = Updates.update(name, "b")
    until(fn -> pass(name).state == :done end, "the pass being done")
    assert pass(name).order == ~w(b)
    refute_received {:drain, "a", _}
    refute_received {:drain, "c", _}

    :ok = Updates.update_all(name)
    until(fn -> pass(name).moved == ~w(a b c) end, "the rest")
    refute_received {:drain, "a", _}
    refute_received {:drain, "b", :hand, 2}
  end

  test "a machine where an answer would be cut is passed over untouched", ctx do
    name =
      start(ctx, %{"a" => Map.put(machine(), :drain, {:pass_over, "waiting"}), "b" => machine()})

    :ok = Updates.update_all(name)
    until(fn -> pass(name).state == :done end, "the pass being done")
    assert pass(name).moved == ~w(b)
    assert pass(name).passed == %{"a" => "waiting"}
    refute_received {:switch, "a", _}
  end

  test "by itself: only a machine behind for longer than the set time, and never mid-turn", ctx do
    Application.put_env(:loopyard, :update_after_ms, 2_000)
    on_exit(fn -> Application.delete_env(:loopyard, :update_after_ms) end)
    name = start(ctx, %{"a" => Map.put(machine(), :busy, true), "b" => machine([])})

    # Behind, but not for long enough yet.
    Process.sleep(500)
    assert pass(name) == nil
    assert is_integer(Updates.view(name).machines["a"].since)
    assert Updates.view(name).machines["b"].since == nil

    # Long enough, but an agent is mid-turn: still nothing.
    Process.sleep(2_500)
    assert pass(name) == nil
    refute_received {:drain, _, _}

    # Its agents are between turns: now.
    Fake.set("a", %{busy: false})
    assert_receive {:drain, "a", :quiet}, 2_000
    assert_receive {:switch, "a", :itself}, 2_000
    until(fn -> match?(%{state: :done, by: :itself}, pass(name)) end, "its pass being done")
    assert Updates.view(name).machines["a"].since == nil
  end

  test "by itself is not tried again at once after it stopped, nor for a machine that went back",
       ctx do
    Application.put_env(:loopyard, :update_after_ms, 1_000)
    on_exit(fn -> Application.delete_env(:loopyard, :update_after_ms) end)

    name = start(ctx, %{"a" => Map.put(machine(), :proof, {:failed, "It does not run."})})
    assert_receive {:drain, "a", :quiet}, 4_000
    until(fn -> match?(%{state: :stopped}, pass(name)) end, "its pass stopping")
    Fake.set("a", %{back: "It went back."})
    Process.sleep(1_500)
    refute_received {:drain, "a", _}
  end

  test "started again mid-pass, it goes on with the same machine at the same step", ctx do
    machines = %{"a" => machine(), "b" => Map.put(machine(), :proof, :waiting), "c" => machine()}
    name = start(ctx, machines)
    :ok = Updates.update_all(name)
    until(fn -> match?(%{at: "b", step: :switching}, pass(name)) end, "the second switching")
    kept = ctx.kept |> File.read!() |> Jason.decode!()
    assert %{"at" => "b", "step" => "switching", "moved" => ["a"]} = kept["pass"]

    # This server stops (as it does for its own update) and starts again.
    stop_supervised!(name)
    flush()
    name = start(ctx, Map.put(machines, "a", machine([])))

    assert %{at: "b", step: :switching, moved: ["a"]} = pass(name)
    # Its held agents are not let go, and it is told once more to switch.
    assert_receive {:release, "b"}, 2_000
    assert_receive {:switch, "b", :hand}, 2_000
    refute_received {:drain, "a", _}
    refute_received {:drain, "b", _}

    Fake.set("b", %{proof: nil, behind: []})
    until(fn -> pass(name).state == :done end, "the pass being done")
    assert pass(name).moved == ~w(a b c)
    assert_received {:pick_up, "b"}
    assert_received {:drain, "c", :hand}
  end

  test "started again while a machine drains, its agents are asked once more", ctx do
    machines = %{"a" => Map.put(machine(), :drained, false)}
    name = start(ctx, machines)
    :ok = Updates.update_all(name)
    assert_receive {:drain, "a", :hand}, 2_000
    stop_supervised!(name)

    start(ctx, machines)
    assert_receive {:drain, "a", :hand}, 2_000
  end

  test "what is kept on disk reads back as the same pass", ctx do
    name = start(ctx, %{"a" => Map.put(machine(), :proof, :waiting)})
    :ok = Updates.update_all(name)
    until(fn -> match?(%{step: :switching}, pass(name)) end, "switching")
    kept = ctx.kept |> File.read!() |> Jason.decode!()
    assert Pass.load(kept["pass"]) == pass(name)
  end

  describe "after a deploy, this server's runner code goes out one machine at a time" do
    setup do
      Application.put_env(:loopyard, :update_roll_settle_ms, 0)
      on_exit(fn -> Application.delete_env(:loopyard, :update_roll_settle_ms) end)
    end

    defp roll(ctx, machines, opts \\ []), do: start(ctx, machines, [roll?: true] ++ opts)
    defp may?(name, id), do: Updates.may_take?(name, id)

    test "by itself, in order, nobody drained: each is offered it only in its turn, once the one before proved",
         ctx do
      machines = %{
        "a" => Map.put(machine(), :proof, :waiting),
        "b" => Map.put(machine(), :proof, :waiting),
        "c" => machine()
      }

      name = roll(ctx, machines)

      # Nobody pressed anything: the first machine has its turn, alone.
      assert_receive {:switch, "a", :roll}, 2_000
      assert_received {:drain, "a", :roll}
      assert_received {:live, "a"}
      assert %{by: :roll, at: "a", step: :switching} = pass(name)
      assert may?(name, "a")
      refute may?(name, "b")
      refute may?(name, "c")
      Process.sleep(300)
      refute_received {:switch, "b", _}

      # It shows it works: the next, and only the next.
      Fake.set("a", %{proof: nil, behind: []})
      assert_receive {:switch, "b", :roll}, 2_000
      assert may?(name, "b")
      refute may?(name, "c")
      Process.sleep(300)
      refute_received {:switch, "c", _}

      Fake.set("b", %{proof: nil, behind: []})
      assert_receive {:switch, "c", :roll}, 2_000
      until(fn -> match?(%{state: :done, moved: ~w(a b c)}, pass(name)) end, "the roll done")
      assert may?(name, "c")
      # Nobody was held for it.
      refute_received {:drain, _, :hand}
      refute_received {:drain, _, :quiet}
    end

    test "a machine that goes back stops it: the rest never took it, and it does not begin again by itself",
         ctx do
      machines = %{
        "a" => machine(),
        "b" => Map.put(machine(), :proof, {:failed, "It went back from 2: it did not start."}),
        "c" => machine()
      }

      name = roll(ctx, machines)
      until(fn -> match?(%{state: :stopped}, pass(name)) end, "the roll stopping")
      assert %{by: :roll, moved: ~w(a), stopped: %{machine: "b", why: why}} = pass(name)
      assert why =~ "went back"
      refute_received {:switch, "c", _}
      refute may?(name, "c")

      # Still behind there: nothing begins again, and the third is held back.
      Process.sleep(500)
      refute_received {:switch, "c", _}
      assert pass(name).state == :stopped
      refute may?(name, "c")

      # Put right (Try again on its page, or the next build): it goes on.
      Fake.set("b", %{proof: nil, behind: []})
      assert_receive {:switch, "c", :roll}, 2_000
      until(fn -> match?(%{state: :done}, pass(name)) end, "the roll done")
      assert may?(name, "c")
    end

    test "a machine that is off does not block: passed over, and takes its turn when it links, one at a time",
         ctx do
      machines = %{
        "a" => machine(),
        "b" => %{attached: false, behind: []},
        "c" => Map.put(machine(), :proof, :waiting)
      }

      name = roll(ctx, machines)
      assert_receive {:switch, "a", :roll}, 2_000
      assert_receive {:switch, "c", :roll}, 2_000
      assert pass(name).passed == %{"b" => "away"}
      refute may?(name, "b")

      # It links while another machine is at its turn: it waits for it.
      Fake.set("b", %{attached: true, behind: ["Loopyard 2"]})
      Process.sleep(300)
      refute_received {:switch, "b", _}
      refute may?(name, "b")

      Fake.set("c", %{proof: nil, behind: []})
      assert_receive {:switch, "b", :roll}, 2_000
      until(fn -> match?(%{state: :done}, pass(name)) end, "the roll done")
      assert Enum.sort(pass(name).moved) == ~w(a b c)
    end

    test "a machine where the switch would cut something is left for when it would not", ctx do
      machines = %{"a" => machine(), "b" => Map.put(machine(), :ready, false), "c" => machine()}
      name = roll(ctx, machines)
      until(fn -> match?(%{state: :done}, pass(name)) end, "the roll done")
      assert pass(name).moved == ~w(a c)
      refute_received {:switch, "b", _}
      refute may?(name, "b")

      Fake.set("b", %{ready: true})
      assert_receive {:switch, "b", :roll}, 4_000
      until(fn -> may?(name, "b") end, "its turn")
    end

    test "given its turn, a machine that says it waits for its agents is let go of, not failed",
         ctx do
      machines = %{"a" => Map.merge(machine(), %{proof: :waiting, waits: true}), "b" => machine()}
      name = roll(ctx, machines)
      assert_receive {:switch, "b", :roll}, 2_000
      until(fn -> match?(%{state: :done}, pass(name)) end, "the roll done")
      assert pass(name).passed == %{"a" => "waiting"}
      assert pass(name).back == %{}
    end

    test "the machines are given a moment to link again after this server starts", ctx do
      Application.put_env(:loopyard, :update_roll_settle_ms, 1_500)
      name = roll(ctx, %{"a" => machine()})
      Process.sleep(700)
      assert pass(name) == nil
      refute may?(name, "a")
      assert_receive {:switch, "a", :roll}, 3_000
    end

    test "started again on the same build nobody is held back twice; another build holds all again",
         ctx do
      name = roll(ctx, %{"a" => machine(), "b" => machine()})
      until(fn -> match?(%{state: :done, moved: ~w(a b)}, pass(name)) end, "the roll done")
      assert may?(name, "a") and may?(name, "b")
      assert %{"key" => "one", "cleared" => cleared} = ctx.kept |> File.read!() |> Jason.decode!()
      assert Enum.sort(cleared) == ~w(a b)

      stop_supervised!(name)
      Application.put_env(:loopyard, :update_roll_settle_ms, 60_000)
      again = roll(ctx, %{"a" => machine([]), "b" => machine([])})
      # Read back before anything is looked at: a machine linking as this
      # server starts is offered what it already had its turn for.
      assert may?(again, "a") and may?(again, "b")

      # A deploy: every machine waits for its turn again.
      Fake.deploy("two")
      Updates.look(again)
      refute may?(again, "a")
      refute may?(again, "b")
    end

    test "a pass a person began that stopped holds the roll back too", ctx do
      machines = %{
        "a" => Map.put(machine(), :proof, {:failed, "It went back from 2: it did not start."}),
        "b" => machine()
      }

      Application.put_env(:loopyard, :update_roll_settle_ms, 60_000)
      name = roll(ctx, machines)
      :ok = Updates.update_all(name)
      until(fn -> match?(%{state: :stopped, by: :hand}, pass(name)) end, "the pass stopping")
      Application.put_env(:loopyard, :update_roll_settle_ms, 0)
      Process.sleep(500)
      refute_received {:switch, "b", _}
      refute may?(name, "b")
    end

    test "where machines take things as they attach (the roll is off), nothing is held back",
         ctx do
      name = start(ctx, %{"a" => machine()})
      Process.sleep(300)
      assert pass(name) == nil
      refute_received {:switch, "a", _}
    end
  end
end
