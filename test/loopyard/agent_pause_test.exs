defmodule Loopyard.AgentPauseTest do
  # An agent held still for an update of its machine, and picked up after
  # (`Loopyard.Agents.Pause`, driven by `Loopyard.Updates`): end to end
  # with the real runner link and the stand-in for Claude. One runner link
  # per VM, so not async.
  use Loopyard.Case, async: false

  alias Loopyard.Agents.Log

  setup do
    Loopyard.Shapes.watch()

    for {key, ms} <- [
          update_finish_ms: 400,
          update_wind_ms: 400,
          update_interrupt_ms: 1_500,
          update_drain_ms: 4_000
        ] do
      Application.put_env(:loopyard, key, ms)
      on_exit(fn -> Application.delete_env(:loopyard, key) end)
    end

    :ok
  end

  defp answers(id, pattern), do: Enum.filter(said(id), &(&1 =~ pattern))
  defp session(id), do: Agents.get(id).session_id
  defp notes(id), do: Enum.map(items(id, :note), & &1.text)
  defp update(id), do: Agents.status(Agents.get(id))[:update]

  defp ready(id, what \\ "the agent"),
    do: eventually(fn -> phase(id) == :ready end, "#{what} being ready")

  defp held(id), do: eventually(fn -> update(id) == :held end, "the agent being held")

  # What Loopyard itself wrote to the agent, oldest first.
  defp told(id),
    do:
      for(
        %{"k" => "in", "ly" => ly, "m" => %{"message" => %{"content" => content}}} <-
          Log.read(id),
        ly in ["update_drain", "update_continue"],
        do: {ly, content |> List.wrap() |> Enum.map_join(&((is_map(&1) && &1["text"]) || &1))}
      )

  defp working(ctx, text \\ "slow build") do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, text)

    eventually(
      fn -> match?([%{status: :running} | _], items(agent.id, :tool)) end,
      "a running step"
    )

    agent
  end

  test "a working agent leaves a note, is stopped, and carries on in the same session", ctx do
    agent = working(ctx)
    first = session(agent.id)

    assert {:ok, :draining} = Agents.pause(agent.id)
    # Asked twice is asked once.
    assert {:ok, :draining} = Agents.pause(agent.id)
    held(agent.id)

    assert phase(agent.id) == :idle
    assert [note] = answers(agent.id, "echo:")
    assert note =~ "session " <> first
    assert "Asked the agent for a note of where it is, before the update." in notes(agent.id)
    assert Enum.any?(notes(agent.id), &(&1 =~ "The agent left a note first."))
    assert [{"update_drain", prompt}] = told(agent.id)
    assert prompt =~ "about to be updated" and prompt =~ "on the same account"
    # It cannot be moved to another account meanwhile.
    assert {:error, text} = Agents.move(agent.id, ctx.b.id)
    assert text =~ "being updated"

    :ok = Agents.pick_up(agent.id)
    eventually(fn -> length(answers(agent.id, "echo:")) == 2 end, "the agent carrying on")
    ready(agent.id)

    assert [_, continued] = answers(agent.id, "echo:")
    assert continued =~ "session " <> first and continued =~ "token sk-ant-tok-a-"
    assert Agents.get(agent.id).incarnation == 2
    assert Agents.get(agent.id).account_id == ctx.a.id
    assert Agents.get(agent.id).paused == nil
    assert update(agent.id) == nil
    assert "Told the agent the update is done, and to carry on." in notes(agent.id)
    assert [_, {"update_continue", line}] = told(agent.id)
    assert line =~ "the update is done" and line =~ "Carry on from your note above."
    # The person's own messages are untouched by Loopyard's.
    assert ["slow build"] == Enum.map(items(agent.id, :user), & &1.text)
  end

  test "what the person writes meanwhile is kept, and delivered after the update, in order",
       ctx do
    agent = working(ctx)
    assert {:ok, :draining} = Agents.pause(agent.id)
    :ok = Agents.send_message(agent.id, "first thing")
    held(agent.id)
    :ok = Agents.send_message(agent.id, "second thing")

    # Nothing starts for them while it is held.
    Process.sleep(300)
    assert phase(agent.id) == :idle
    assert Agents.status(Agents.get(agent.id)).queued == 2
    assert length(answers(agent.id, "echo:")) == 1

    :ok = Agents.pick_up(agent.id)
    eventually(fn -> Agents.status(Agents.get(agent.id)).queued == 0 end, "the queue going")
    eventually(fn -> length(answers(agent.id, "echo:")) >= 3 end, "both being answered")
    ready(agent.id)

    # The line that the update is done went first, then theirs, once each.
    ins =
      for %{"k" => k} = e <- Log.read(agent.id), k in ["in", "sent"], e["x"], do: e["ly"] || k

    assert Enum.drop_while(ins, &(&1 != "update_continue")) |> Enum.take(2) ==
             ["update_continue", "sent"]

    assert ["slow build", "first thing", "second thing"] ==
             Enum.map(items(agent.id, :user), & &1.text)
  end

  describe "the turn is let finish first" do
    setup do
      Application.put_env(:loopyard, :update_finish_ms, 20_000)
      :ok
    end

    defp interrupts(id),
      do:
        for(
          %{"k" => "in", "m" => m} <- Log.read(id),
          Jason.encode!(m) =~ ~s("subtype":"interrupt"),
          do: m
        )

    defp finishing?(id), do: Agents.status(Agents.get(id))[:finishing] == true

    test "a turn that finishes by itself in time is never interrupted, and no turn starts meanwhile",
         ctx do
      agent = agent(ctx)
      :ok = Agents.send_message(agent.id, "later please")
      eventually(fn -> phase(agent.id) == :working end, "the turn starting")

      assert {:ok, :draining} = Agents.pause(agent.id)
      assert finishing?(agent.id)
      assert phase(agent.id) == :working
      # What the person writes now starts no turn, and steers none.
      :ok = Agents.send_message(agent.id, "meanwhile")

      held(agent.id)
      assert [_once] = answers(agent.id, "later:")
      assert interrupts(agent.id) == []
      assert told(agent.id) == []
      assert Enum.any?(notes(agent.id), &(&1 =~ "Stopped between turns for an update"))
      refute Enum.any?(notes(agent.id), &(&1 =~ "Asked the agent for a note"))
      assert Agents.status(Agents.get(agent.id)).queued == 1
      assert answers(agent.id, "echo:") == []

      :ok = Agents.pick_up(agent.id)
      eventually(fn -> answers(agent.id, "echo:") != [] end, "what was written, after")
      # It had finished: nothing to be told to carry on with.
      assert told(agent.id) == []
      assert ["later please", "meanwhile"] == Enum.map(items(agent.id, :user), & &1.text)
    end

    test "Stop now skips the wait: interrupted, asked for the note and held", ctx do
      agent = working(ctx)
      assert {:ok, :draining} = Agents.pause(agent.id)
      Process.sleep(500)
      # Still being let finish: nothing asked of it yet.
      assert finishing?(agent.id)
      assert phase(agent.id) == :working
      assert interrupts(agent.id) == []
      assert told(agent.id) == []

      :ok = Agents.hurry(agent.id)
      held(agent.id)
      refute finishing?(agent.id)
      assert [_] = interrupts(agent.id)
      assert [{"update_drain", _}] = told(agent.id)
      assert Enum.any?(notes(agent.id), &(&1 =~ "The agent left a note first."))
      # Pressed again, or for an agent not being let finish: nothing.
      :ok = Agents.hurry(agent.id)
      assert update(agent.id) == :held
    end

    test "the time running out interrupts it and asks for the note", ctx do
      Application.put_env(:loopyard, :update_finish_ms, 600)
      agent = working(ctx)
      assert {:ok, :draining} = Agents.pause(agent.id)
      Process.sleep(250)
      assert interrupts(agent.id) == []
      held(agent.id)
      assert [_] = interrupts(agent.id)
      assert [{"update_drain", _}] = told(agent.id)
    end

    test "given up on while its turn is let finish, it simply goes on", ctx do
      agent = agent(ctx)
      :ok = Agents.send_message(agent.id, "later please")
      eventually(fn -> phase(agent.id) == :working end, "the turn starting")
      proc = Agents.proc_id(Agents.get(agent.id))

      assert {:ok, :draining} = Agents.pause(agent.id)
      :ok = Agents.send_message(agent.id, "meanwhile")
      :ok = Agents.pick_up(agent.id)
      assert update(agent.id) == nil

      eventually(fn -> answers(agent.id, "later:") != [] end, "its turn finishing")
      eventually(fn -> answers(agent.id, "echo:") != [] end, "what was written")
      assert Agents.proc_id(Agents.get(agent.id)) == proc
      assert Agents.get(agent.id).incarnation == 1
      assert interrupts(agent.id) == []
      assert told(agent.id) == []
    end

    test "the steps, alone: what a turn left going gets its own while, and a question is left" do
      alias Loopyard.Agents.Pause

      look = %{proc?: true, phase: :working, waiting?: false, going?: false, can_note?: true}
      assert {%{stage: :finishing} = pause, [{:timer, 20_000}]} = Pause.begin(look, :hand)
      assert Pause.holds?(pause)
      assert Pause.waiting?(pause)
      assert Pause.word(pause) == :draining

      # The turn ended by itself with nothing going: stopped between turns.
      assert {%{stage: :stopping, how: :between, continue: false}, [:stop, _]} =
               Pause.turn_closed(pause, false)

      # It left a background command: that gets its while, then the note.
      assert {%{stage: :winding} = winding, [{:timer, _}, :recheck]} =
               Pause.turn_closed(pause, true)

      assert {^winding, [:recheck]} = Pause.recheck(winding, true)
      assert {%{stage: :stopping, how: :between}, _} = Pause.recheck(winding, false)
      assert {%{stage: :noting}, [:say_note, _]} = Pause.timeout(winding)
      assert {%{stage: :noting}, [:say_note, _]} = Pause.hurry(winding)

      # Out of time mid-turn: interrupted. Waiting on the person by then: left.
      assert {%{stage: :interrupting}, [:interrupt, _]} = Pause.timeout(pause)
      assert {%{stage: :interrupting}, [:interrupt, _]} = Pause.hurry(pause)
      assert {%{stage: :held, how: :left}, [:keep]} = Pause.timeout(pause, true)

      # Between turns with something going: its while first, not the note at once.
      assert {%{stage: :winding}, [{:timer, _}, :recheck]} =
               Pause.begin(%{look | phase: :ready, going?: true}, :hand)

      # Stop now means nothing once it is past the wait.
      held = %{pause | stage: :held}
      assert {^held, []} = Pause.hurry(held)
    end
  end

  test "a sub-agent is given a while to finish, then the agent is asked to wind down", ctx do
    agent = working(ctx, "sub look around")
    assert Agents.view(agent.id).going != []

    assert {:ok, :draining} = Agents.pause(agent.id)
    # Not interrupted at once: the sub-agent has its while.
    Process.sleep(150)
    assert phase(agent.id) == :working
    assert told(agent.id) == []

    held(agent.id)
    assert [{"update_drain", _}] = told(agent.id)
    assert Enum.any?(notes(agent.id), &(&1 =~ "The agent left a note first."))

    :ok = Agents.pick_up(agent.id)
    eventually(fn -> length(answers(agent.id, "echo:")) == 2 end, "the agent carrying on")
    assert [_, {"update_continue", _}] = told(agent.id)
  end

  test "between turns with a background command: asked for a note, and told after what was stopped",
       ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "bg start the server")
    ready(agent.id)
    eventually(fn -> Agents.status(Agents.get(agent.id)).background == 1 end, "its command")

    assert {:ok, :draining} = Agents.pause(agent.id)
    held(agent.id)
    assert [{"update_drain", _}] = told(agent.id)
    assert Enum.any?(notes(agent.id), &(&1 =~ "Stopped in the background: sleep 600"))

    :ok = Agents.pick_up(agent.id)
    eventually(fn -> match?([_, {"update_continue", _}], told(agent.id)) end, "being told")
    assert [_, {"update_continue", line}] = told(agent.id)
    assert line =~ "sleep 600" and line =~ "Start them again if the work still needs them."
  end

  test "its conversation says what it stopped for, also after its server is started again", ctx do
    why = "an update of Claude Code to 2.1.355"
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")
    ready(agent.id)
    assert {:ok, _} = Agents.pause(agent.id, :hand, why)
    held(agent.id)
    assert "Stopped between turns for an update of Claude Code to 2.1.355." in notes(agent.id)
    assert %{"why" => ^why} = Agents.get(agent.id).paused
    :ok = Agents.pick_up(agent.id)

    # As kept on disk: what is read back says the same.
    alias Loopyard.Agents.Pause
    look = %{proc?: false, phase: :idle, waiting?: false, going?: false, can_note?: false}
    {pause, _} = Pause.begin(look, :hand, why)
    pause = Pause.resumes(pause, [%{"id" => "a1", "name" => "Look around", "tool" => "t"}])

    assert pause |> Pause.dump() |> Jason.encode!() |> Jason.decode!() |> Pause.load() ==
             %{pause | can_note: true}
  end

  test "a sub-agent cut by the update: after, Claude is asked to have it go on, by its id", ctx do
    agent = working(ctx, "sub look around")
    eventually(fn -> Agents.status(Agents.get(agent.id)).work != [] end, "its sub-agent")

    [%{id: id, name: "Look around", agent: true, at: at}] =
      Agents.status(Agents.get(agent.id)).work

    assert_in_delta at, Loopyard.now(), 60_000

    assert {:ok, :draining} = Agents.pause(agent.id)
    held(agent.id)
    assert [%{"id" => ^id}] = Agents.get(agent.id).paused["resume"]
    :ok = Agents.pick_up(agent.id)
    eventually(fn -> match?([_, {"update_continue", _}], told(agent.id)) end, "being told")
    [_, {_, line}] = told(agent.id)
    assert line =~ "Look around (agent id #{id})" and line =~ "SendMessage"
  end

  test "a coding agent that cannot have a sub-agent go on is only told what was stopped" do
    alias Loopyard.Inference.Tasks
    task = %{id: "a1", name: "Look around"}
    assert Tasks.resume_words("claude", [task]) =~ "a1"
    assert Tasks.resume_words("codex", [task]) == nil
    assert Tasks.resume_words("claude", []) == nil
    said = Loopyard.Inference.Handoff.update_continue_prompt(:noted, [], ["Look around"], nil)
    assert said =~ "were stopped: Look around." and not (said =~ "SendMessage")
  end

  test "an agent waiting on an approval is left as it is, and waits on the same request after",
       ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "run rm -rf build")

    [ask] =
      eventually(
        fn ->
          case Enum.filter(Agents.view(agent.id).items, &(&1[:status] == :open)) do
            [] -> nil
            open -> open
          end
        end,
        "the approval"
      )

    proc = Agents.proc_id(Agents.get(agent.id))

    assert {:ok, :held} = Agents.pause(agent.id)
    :ok = Agents.send_message(agent.id, "and then this")
    Process.sleep(200)

    # Not interrupted, not stopped, not asked anything.
    assert told(agent.id) == []
    assert Agents.proc_id(Agents.get(agent.id)) == proc
    assert Agents.status(Agents.get(agent.id)).waiting
    assert [^ask] = Enum.filter(Agents.view(agent.id).items, &(&1[:status] == :open))

    :ok = Agents.pick_up(agent.id)
    assert update(agent.id) == nil
    assert Agents.proc_id(Agents.get(agent.id)) == proc
    assert Agents.get(agent.id).incarnation == 1
    assert [^ask] = Enum.filter(Agents.view(agent.id).items, &(&1[:status] == :open))
    assert told(agent.id) == []

    # The same card still answers the same request.
    "ask:" <> request = ask.id
    :ok = Agents.answer(agent.id, request, :allow)
    eventually(fn -> answers(agent.id, "you answered") != [] end, "its answer arriving")
  end

  test "an agent that does not settle is stopped as it is, and its record says so", ctx do
    # It ignores the interrupt, so its turn never ends.
    agent = working(ctx, "slow ignore once")
    first = session(agent.id)

    assert {:ok, :draining} = Agents.pause(agent.id)
    held(agent.id)

    assert told(agent.id) == []
    assert Enum.any?(notes(agent.id), &(&1 =~ "it did not settle in time. No note."))
    assert Enum.any?(notes(agent.id), &(&1 =~ "Running when it stopped"))

    :ok = Agents.pick_up(agent.id)
    eventually(fn -> answers(agent.id, "echo:") != [] end, "the agent carrying on")
    assert [{"update_continue", line}] = told(agent.id)
    assert line =~ "stopped part-way for an update" and line =~ "Check the state of the work"
    assert hd(answers(agent.id, "echo:")) =~ "session " <> first
  end

  test "an agent between turns is stopped and started again, with nothing said to it", ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")
    ready(agent.id)
    first = session(agent.id)

    assert {:ok, :draining} = Agents.pause(agent.id)
    held(agent.id)
    assert Enum.any?(notes(agent.id), &(&1 =~ "Stopped between turns for an update"))

    :ok = Agents.pick_up(agent.id)
    ready(agent.id)
    assert update(agent.id) == nil
    assert told(agent.id) == []
    assert session(agent.id) == first
    assert length(answers(agent.id, "echo:")) == 1
  end

  test "an agent with no process holds what is written until the update is over", ctx do
    agent = agent(ctx)
    assert {:ok, :held} = Agents.pause(agent.id)
    :ok = Agents.send_message(agent.id, "hello")
    Process.sleep(300)
    assert phase(agent.id) == :idle

    :ok = Agents.pick_up(agent.id)
    eventually(fn -> answers(agent.id, "echo:") != [] end, "an answer")
    assert told(agent.id) == []
  end

  test "never mid-turn unless a person pressed: a working agent says it is busy", ctx do
    agent = working(ctx)
    assert :busy = Agents.pause(agent.id, :quiet)
    assert update(agent.id) == nil
    assert phase(agent.id) == :working
    assert told(agent.id) == []
  end

  test "picked up before it settled, it finishes settling and starts again at once", ctx do
    agent = working(ctx)
    assert {:ok, :draining} = Agents.pause(agent.id)
    # Past being let finish: interrupted, and on its way to being held.
    :ok = Agents.hurry(agent.id)
    :ok = Agents.pick_up(agent.id)

    eventually(fn -> length(answers(agent.id, "echo:")) == 2 end, "the agent carrying on")
    ready(agent.id)
    assert update(agent.id) == nil
    assert [{"update_drain", _}, {"update_continue", _}] = told(agent.id)
  end

  test "a process that ends before it is up for the pick up does not hold the agent for ever" do
    alias Loopyard.Agents.Pause

    pause = %{
      stage: :starting,
      how: :noted,
      continue: true,
      interrupted: ["Bash"],
      background: [],
      resume: []
    }

    # Over, and what it was to be told waits for its next start.
    assert {nil, [:keep, {:say_continue, :noted, ["Bash"], [], []}]} = Pause.ended(pause)
    assert {nil, [:keep]} = Pause.ended(%{stage: :starting, how: :between, continue: false})
  end

  test "a held agent is still held after its server is started again, and is picked up", ctx do
    agent = working(ctx)
    first = session(agent.id)
    assert {:ok, :draining} = Agents.pause(agent.id)
    held(agent.id)
    assert %{"stage" => "held", "how" => "noted"} = Agents.get(agent.id).paused

    [{pid, _}] = Registry.lookup(Loopyard.Agents.Registry, agent.id)
    ref = Process.monitor(pid)
    GenServer.stop(pid, :shutdown)
    assert_receive {:DOWN, ^ref, _, _, _}, 2_000

    :ok = Agents.send_message(agent.id, "while it was down")
    assert update(agent.id) == :held
    assert phase(agent.id) == :idle

    :ok = Agents.pick_up(agent.id)
    eventually(fn -> length(answers(agent.id, "echo:")) >= 2 end, "the agent carrying on")
    assert [_, {"update_continue", _}] = told(agent.id)
    assert Enum.at(answers(agent.id, "echo:"), 1) =~ "session " <> first
  end
end
