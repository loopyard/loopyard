defmodule Loopyard.MovesQueueTest do
  # Several agents moved to one machine, one after another
  # (`Loopyard.Moves.Queue`), over two real runner links in this VM and real
  # folders. The agents here never ran, so they move at once: what a
  # process prints goes out by the first link only (see moves_test.exs).
  use Loopyard.Case, async: false

  use LoopyardWeb, :verified_routes

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Loopyard.Moves.Queue

  @endpoint LoopyardWeb.Endpoint

  setup ctx do
    Loopyard.Shapes.watch()

    tmp =
      LoopyardRunner.Roots.real(
        Path.join(System.tmp_dir!(), "ly-queue-#{System.unique_integer([:positive])}")
      )

    File.mkdir_p!(Path.join(tmp, "new"))
    {second, link} = joined("second-#{System.unique_integer([:positive])}")
    start_supervised!({LoopyardRunner.Link, Keyword.put(link, :name, :second_link)}, id: :second)
    eventually(fn -> Machines.attached?(second.id) end)

    on_exit(fn ->
      Queue.clear()
      Machines.remove(second.id)
      File.rm_rf(tmp)
    end)

    {:ok, Map.merge(ctx, %{tmp: tmp, second: second, under: Path.join(tmp, "new")})}
  end

  # An agent on the second machine, in a folder of its own.
  defp there(ctx, name, folder \\ nil) do
    folder = folder || Path.join([ctx.tmp, "old", name])
    File.mkdir_p!(Path.join(folder, "lib"))
    File.write!(Path.join(folder, "lib/#{name}.ex"), "# #{name}\n")
    agent(ctx, %{"folder" => folder, "name" => name, "machine_id" => ctx.second.id})
  end

  defp over,
    do: eventually(fn -> match?(%{"running" => false}, Queue.get()) end, "the queue over", 600)

  defp states, do: Map.new(Queue.get()["items"], &{&1["name"], &1["state"]})

  test "four agents, one after another: the second fails, the rest are moved, each is said",
       ctx do
    [a, b, c, d] = for name <- ~w(a b c d), do: there(ctx, name)
    plan = Queue.plan([a.id, b.id, c.id, d.id], ctx.machine.id, ctx.under)

    assert plan["ok"] and plan["fits"]
    assert Enum.all?(plan["items"], & &1["ok"])
    assert plan["bytes"] == Enum.sum(Enum.map(plan["items"], & &1["bytes"]))
    assert is_integer(plan["free"])
    # Nothing has changed yet.
    assert File.ls!(ctx.under) == []

    # Where the second goes is taken between the summary and its turn.
    File.mkdir_p!(Path.join(ctx.under, "b"))
    File.write!(Path.join(ctx.under, "b/mine"), "kept")

    assert :ok = Queue.start(plan)
    assert {:error, "Agents are being moved already" <> _} = Queue.start(plan)
    over()

    assert states() == %{"a" => "done", "b" => "failed", "c" => "done", "d" => "done"},
           "said: #{inspect(Map.new(Queue.get()["items"], &{&1["name"], &1["said"]}))}"

    failed = Enum.find(Queue.get()["items"], &(&1["name"] == "b"))
    assert failed["said"] =~ "there already"

    for agent <- [a, c, d] do
      moved = Agents.get(agent.id)
      assert moved.machine_id == ctx.machine.id
      assert Agents.full_folder(moved) == Path.join(ctx.under, agent.name)

      assert File.read!(Path.join([ctx.under, agent.name, "lib/#{agent.name}.ex"])) ==
               "# #{agent.name}\n"
    end

    # The one that failed is where it was, and what was in its way is as it was.
    assert Agents.get(b.id).machine_id == ctx.second.id
    assert File.ls!(Path.join(ctx.under, "b")) == ["mine"]
    # The folders they came from are untouched.
    for name <- ~w(a b c d),
        do:
          assert(File.read!(Path.join([ctx.tmp, "old", name, "lib/#{name}.ex"])) == "# #{name}\n")

    assert Path.wildcard(Path.join(ctx.tmp, "**/.loopyard-arriving-*"), match_dot: true) == []
    # Kept on disk, and put away when asked.
    assert File.exists?(Loopyard.path(["moves", "queue.json"]))
    assert :ok = Queue.clear()
    assert Queue.get() == nil
  end

  test "agents that share a folder go together: the folder once", ctx do
    shared = Path.join(ctx.tmp, "old/shared")
    first = there(ctx, "first", shared)
    second = there(ctx, "second", shared)
    alone = there(ctx, "alone")

    plan = Queue.plan([first.id, second.id, alone.id], ctx.machine.id, ctx.under)
    assert plan["ok"]
    [one, two, three] = plan["items"]
    assert one["ride"] == nil and three["ride"] == nil
    assert two["ride"] == "first" and two["ok"]
    # The shared folder is counted once.
    assert two["bytes"] == 0
    assert plan["bytes"] == one["bytes"] + three["bytes"]

    assert :ok = Queue.start(plan)
    over()

    assert states() == %{"first" => "done", "second" => "done", "alone" => "done"},
           "said: #{inspect(Map.new(Queue.get()["items"], &{&1["name"], &1["said"]}))}"

    for agent <- [first, second] do
      moved = Agents.get(agent.id)
      assert moved.machine_id == ctx.machine.id
      assert Agents.full_folder(moved) == Path.join(ctx.under, "shared")
    end

    assert Enum.sort(File.ls!(Path.join(ctx.under, "shared/lib"))) == ["first.ex", "second.ex"]
  end

  test "an agent whose folder was to go with one that did not move is left where it is", ctx do
    shared = Path.join(ctx.tmp, "old/shared")
    first = there(ctx, "first", shared)
    second = there(ctx, "second", shared)
    plan = Queue.plan([first.id, second.id], ctx.machine.id, ctx.under)
    assert plan["ok"]
    File.mkdir_p!(Path.join(ctx.under, "shared"))
    File.write!(Path.join(ctx.under, "shared/mine"), "kept")

    assert :ok = Queue.start(plan)
    over()
    assert states() == %{"first" => "failed", "second" => "left"}
    assert Enum.find(Queue.get()["items"], &(&1["name"] == "second"))["said"] =~ "go with first"
    assert Agents.get(first.id).machine_id == ctx.second.id
    assert Agents.get(second.id).machine_id == ctx.second.id
    assert File.ls!(Path.join(ctx.under, "shared")) == ["mine"]
  end

  test "a queue kept on disk is picked up by a server that starts again", ctx do
    [a, b] = for name <- ~w(a b), do: there(ctx, name)
    plan = Queue.plan([a.id, b.id], ctx.machine.id, ctx.under)
    # As it stood when the server stopped: the first was moving, the second waited.
    [one, two] = plan["items"]

    queue = %{
      "id" => Loopyard.new_id(),
      "to" => plan["to"],
      "to_name" => plan["to_name"],
      "started_at" => Loopyard.now(),
      "items" => [Map.put(one, "state", "moving"), two]
    }

    File.mkdir_p!(Loopyard.path(["moves"]))
    File.write!(Loopyard.path(["moves", "queue.json"]), Jason.encode!(queue))
    was = Process.whereis(Queue)
    GenServer.stop(Queue)
    eventually(fn -> Process.whereis(Queue) not in [nil, was] end, "the queue started again")
    over()

    # The one that was moving is where it was (its move was put back), and
    # is said so; the one that waited was moved.
    assert states() == %{"a" => "failed", "b" => "done"}
    assert Enum.find(Queue.get()["items"], &(&1["name"] == "a"))["said"] =~ "put back"
    assert Agents.get(a.id).machine_id == ctx.second.id
    assert Agents.get(b.id).machine_id == ctx.machine.id
  end

  test "the page: choose agents and a machine, read one summary, Move, and see how each ended",
       ctx do
    conn = Loopyard.TestSession.conn(build_conn())
    [a, b] = for name <- ~w(a b), do: there(ctx, name)
    {:ok, page, _html} = live(conn, ~p"/moves?from=#{ctx.second.id}")
    assert has_element?(page, ~s|#moves-sheet[data-shell-present="sheet"]|)
    # Agents at rest are ticked to begin with.
    assert has_element?(page, ~s|#moves-pick [data-agent="#{a.id}"] input[checked]|)
    assert has_element?(page, ~s|#moves-pick [data-agent="#{b.id}"] input[checked]|)
    refute has_element?(page, ~s|#moves-pick [data-machine="#{ctx.second.id}"]|)

    page
    |> form("#moves-pick", %{
      "picked" => ["", a.id, b.id],
      "to" => ctx.machine.id,
      "under" => ctx.under
    })
    |> render_submit()

    eventually(fn -> has_element?(page, "#moves-summary") end, "the summary")
    assert has_element?(page, ~s|#moves-summary [data-agent="#{a.id}"][data-ok="true"]|)
    assert has_element?(page, "#moves-total", "2 agents")
    assert has_element?(page, "#moves-go:not([disabled])")
    refute render(page) =~ "—"
    assert File.ls!(ctx.under) == []

    page |> element("#moves-go") |> render_click()
    over()

    assert states() == %{"a" => "done", "b" => "done"},
           "said: #{inspect(Map.new(Queue.get()["items"], &{&1["name"], &1["said"]}))}"

    eventually(
      fn ->
        has_element?(page, ~s|#moves-queue [data-agent="#{a.id}"][data-state="done"]|) and
          has_element?(page, ~s|#moves-queue [data-agent="#{b.id}"][data-state="done"]|)
      end,
      "both moved, on the page",
      600
    )

    assert has_element?(page, "#moves-queue", "Continued on #{ctx.machine.name}")
    page |> element("#moves-clear") |> render_click()
    eventually(fn -> not has_element?(page, "#moves-queue") end, "the list put away")
  end

  test "archived and never-started agents move without starting, and start there once brought back",
       ctx do
    kept = there(ctx, "kept")
    shelved = there(ctx, "shelved")
    File.write!(Path.join([ctx.tmp, "old", "shelved", ".env"]), "SECRET=1\n")
    :ok = Agents.archive(shelved.id)
    assert Agents.get(shelved.id).archived

    # The page lists it with the others, marked, and not chosen by itself.
    conn = Loopyard.TestSession.conn(build_conn())
    {:ok, page, _html} = live(conn, ~p"/moves?from=#{ctx.second.id}")

    assert has_element?(page, ~s|#moves-pick [data-agent="#{shelved.id}"]|, "Archived")
    refute has_element?(page, ~s|#moves-pick [data-agent="#{shelved.id}"] input[checked]|)

    plan = Queue.plan([kept.id, shelved.id], ctx.machine.id, ctx.under)
    assert plan["ok"] and Enum.all?(plan["items"], & &1["ok"])
    assert :ok = Queue.start(plan)
    over()
    assert states() == %{"kept" => "done", "shelved" => "done"}

    for agent <- [kept, shelved] do
      assert Agents.get(agent.id).machine_id == ctx.machine.id
      assert File.exists?(Path.join([ctx.under, agent.name, "lib/#{agent.name}.ex"]))
    end

    assert File.read!(Path.join([ctx.under, "shelved", ".env"])) == "SECRET=1\n"
    # Nothing was started, and the archived one is still archived, with no server.
    assert Agents.get(shelved.id).archived
    assert Registry.lookup(Loopyard.Agents.Registry, shelved.id) == []
    assert Agents.status(Agents.get(kept.id)).phase == :idle
    assert Loopyard.Moves.kept(shelved.id) == nil
    assert Agents.get(shelved.id).arrival_note =~ "you now run on #{ctx.machine.name}"

    # Brought back from the list of what moved, it starts on the new machine.
    eventually(
      fn -> has_element?(page, ~s|#moves-queue [data-unarchive="#{shelved.id}"]|) end,
      "the way to bring it back"
    )

    page |> element(~s|[data-unarchive="#{shelved.id}"]|) |> render_click()
    refute Agents.get(shelved.id).archived
    refute has_element?(page, ~s|[data-unarchive="#{shelved.id}"]|)

    :ok = Agents.send_message(shelved.id, "hello")

    eventually(
      fn -> said(shelved.id) |> Enum.any?(&(&1 =~ "echo:")) end,
      "an answer on the new machine"
    )

    assert Agents.full_folder(Agents.get(shelved.id)) == Path.join(ctx.under, "shelved")

    told =
      for %{kind: :note, text: text} <- Agents.view(shelved.id).items, is_binary(text), do: text

    assert Enum.any?(told, &(&1 =~ "on another machine now"))
  end

  test "an archived agent's move that was under way when the server stopped goes on", ctx do
    shelved = there(ctx, "shelved")
    :ok = Agents.archive(shelved.id)
    plan = Agents.move_plan(shelved.id, ctx.machine.id, %{"path" => Path.join(ctx.under, "s")})
    assert plan["ok"]
    assert {:error, "It is archived" <> _} = Agents.move_machine(shelved.id, plan)

    # As a server that stopped mid-move leaves it.
    Loopyard.Moves.keep(shelved.id, plan, "carrying")
    id = shelved.id
    assert [{^id, run}] = Loopyard.Moves.recover_archived()
    assert {:error, "It is being moved" <> _} = Agents.unarchive(id)
    test = self()
    assert :ok = run.(&send(test, {:progress, &1}))
    assert_received {:progress, %{"all" => %{"of" => _}}}
    assert Loopyard.Moves.kept(shelved.id) == nil
    assert %{archived: true, machine_id: to} = Agents.get(shelved.id)
    assert to == ctx.machine.id
    assert File.exists?(Path.join([ctx.under, "s", "lib/shelved.ex"]))

    # And one that had put everything in place is finished.
    Loopyard.Store.put(%{Agents.get(shelved.id) | machine_id: ctx.second.id})
    result = %{"folder" => "/there", "resumed" => false, "left" => [], "beside" => []}
    Loopyard.Moves.keep(shelved.id, Map.put(plan, "result", result), "placed")
    assert [] = Loopyard.Moves.recover_archived()
    assert %{machine_id: to, folder: "/there"} = Agents.get(shelved.id)
    assert to == ctx.machine.id
  end
end
