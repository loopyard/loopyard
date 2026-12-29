defmodule Loopyard.Moving do
  @moduledoc """
  For tests of moves: the test machine and a second one, whose link goes
  through a proxy that can cut it (`Loopyard.CutProxy`), a folder to move
  and an agent in it.

  Both runners are in this VM and share its processes, and what a process
  prints goes out by the first one's link. So an agent is only seen running
  on `ctx.machine`; that it came up on the second machine is said here
  (`up_there/2`), as that machine's runner would.
  """
  import ExUnit.Assertions
  import ExUnit.Callbacks
  import Loopyard.Case

  alias Loopyard.{Agents, CutProxy, Machines, Moves}

  def moving(ctx) do
    tmp = Path.join(System.tmp_dir!(), "ly-moving-#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp)
    tmp = LoopyardRunner.Roots.real(tmp)
    on_exit(fn -> File.rm_rf(tmp) end)

    {second, link} = joined("second-#{System.unique_integer([:positive])}")
    proxy = start_supervised!({CutProxy, link[:link]}, id: :proxy)
    link = Keyword.merge(link, name: :second_link, link: CutProxy.address(proxy))
    start_supervised!({LoopyardRunner.Link, link}, id: :second)
    eventually(fn -> Machines.attached?(second.id) end)
    on_exit(fn -> Machines.remove(second.id) end)

    claude = Path.join(tmp, "claude")
    wrapper = Path.join(tmp, "claude-cmd")
    fake = Path.expand("fake_claude_sessions", __DIR__)
    File.write!(wrapper, "#!/bin/sh\nFAKE_CLAUDE_HOME='#{claude}' exec '#{fake}' \"$@\"\n")
    File.chmod!(wrapper, 0o755)
    setting(:loopyard, :claude_cmd, wrapper)
    setting(:loopyard_runner, :claude_dir, claude)

    from = Path.join(tmp, "old/shop")
    File.mkdir_p!(Path.join(from, "lib"))
    File.write!(Path.join(from, "lib/shop.ex"), "defmodule Shop do\nend\n")
    File.write!(Path.join(from, "run.sh"), "#!/bin/sh\n")
    File.chmod!(Path.join(from, "run.sh"), 0o755)
    File.ln_s!("lib/shop.ex", Path.join(from, "link"))

    Map.merge(ctx, %{
      tmp: tmp,
      second: second,
      second_link: link,
      proxy: proxy,
      from: from,
      to: Path.join(tmp, "new/shop"),
      claude: claude
    })
  end

  @doc "Set an application's setting until the test is over."
  def setting(app, key, value) do
    was = Application.fetch_env(app, key)
    Application.put_env(app, key, value)

    on_exit(fn ->
      case was do
        {:ok, was} -> Application.put_env(app, key, was)
        :error -> Application.delete_env(app, key)
      end
    end)
  end

  @doc "How long stages may take, in ms, for this test (`Loopyard.Moves.Stage.timeout/2`)."
  def stages(ms), do: setting(:loopyard, :move_stage_ms, ms)

  @doc "An agent in the middle of a turn that does not end by itself."
  def working(ctx, text \\ "slow build") do
    agent = agent(ctx, %{"folder" => ctx.from, "name" => "shop"})
    :ok = Agents.send_message(agent.id, text)
    eventually(fn -> match?([%{status: :running}], items(agent.id, :tool)) end, "a running tool")
    agent
  end

  def plan(agent, ctx, opts \\ %{}) do
    plan = Agents.move_plan(agent.id, ctx.second.id, Map.merge(%{"path" => ctx.to}, opts))
    assert plan["ok"], inspect(plan["checks"] || plan["problem"])
    plan
  end

  def stage(id), do: (Agents.view(id).move || %{})[:stage]

  def at(id, stage, tries \\ 800) do
    eventually(fn -> stage(id) == stage end, "the move being #{stage}", tries)
  end

  def server(id) do
    [{pid, _}] = Registry.lookup(Loopyard.Agents.Registry, id)
    pid
  end

  @doc "As a server that stops and starts again: only what is on disk is left."
  def restart(id) do
    # Agents' supervisor gives up at more than three in five seconds.
    last = Process.get(:restarted, 0)
    Process.sleep(max(last + 2_000 - Loopyard.now(), 0))
    Process.put(:restarted, Loopyard.now())
    pid = server(id)
    ref = Process.monitor(pid)
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^ref, _, _, _}

    eventually(
      fn ->
        case Registry.lookup(Loopyard.Agents.Registry, id) do
          [{new, _}] when new != pid -> match?(%{}, :sys.get_state(new))
          _ -> false
        end
      end,
      "the agent's server being back"
    )
  end

  @doc "A machine's runner stops and starts again: `:first` or `:second`."
  def restart_runner(:first, ctx) do
    stop_supervised(LoopyardRunner.Link)
    start_supervised!({LoopyardRunner.Link, ctx.link})
  end

  def restart_runner(:second, ctx) do
    stop_supervised(:second)
    start_supervised!({LoopyardRunner.Link, ctx.second_link}, id: :second)
  end

  @doc """
  The machine's runner is from before a folder that was left could be looked
  at: it does not know the questions, and says only that something is there.
  What gives it its update back is returned.
  """
  def before_lists(machine) do
    real = Machines.runner(machine)
    old = spawn(fn -> old_runner(machine, real) end)
    through(machine, old)
    on_exit(fn -> if Machines.runner(machine) == old, do: through(machine, real) end)
    fn -> through(machine, real) end
  end

  # Only the process that owns the table of runners may write to it.
  defp through(machine, pid) do
    :sys.replace_state(Machines, fn state ->
      # As a test ends the machine may have gone in between.
      for {^machine, attached} <- :ets.lookup(:loopyard_machines_live, machine),
          do: :ets.insert(:loopyard_machines_live, {machine, %{attached | pid: pid}})

      state
    end)
  end

  defp old_runner(machine, real) do
    receive do
      {:send, {:pack, ref, "source" <> _, _params}} ->
        Moves.answered(machine, ref, %{"ok" => false, "why" => "not understood"})

      {:send, {:pack, ref, "room", params}} ->
        answer = LoopyardRunner.Pack.ask("room", Map.delete(params, "over"))
        Moves.answered(machine, ref, answer)

      other ->
        send(real, other)
    end

    old_runner(machine, real)
  end

  @doc "The process started on the second machine answers, as its runner would say."
  def up_there(id, ctx) do
    proc = Agents.proc_id(Agents.get(id))
    line = ~s({"type":"system","subtype":"init","session_id":"sess-there","model":"m"})
    Agents.from_runner(ctx.second.id, {:started, proc, 1})
    Agents.from_runner(ctx.second.id, {:output, proc, 1, line})
  end

  def notes(id),
    do: for(%{kind: :note, text: text} <- Agents.view(id).items, is_binary(text), do: text)

  def said?(id, words), do: Enum.any?(notes(id), &(&1 =~ words))

  @doc "Whether the agent itself was told this (what it reads, not what the page shows)."
  def told?(id, words),
    do:
      Enum.any?(
        Agents.Log.read(id),
        &(&1["k"] in ["in", "out"] and &1["m"]["type"] == "user" and
            Jason.encode!(&1["m"]) =~ words)
      )

  def listing(dir) do
    for path <- Path.wildcard(Path.join(dir, "**"), match_dot: true), into: %{} do
      stat = File.lstat!(path, time: :posix)
      bytes = if stat.type == :regular, do: {stat.mtime, :crypto.hash(:sha256, File.read!(path))}
      {Path.relative_to(path, dir), {stat.type, stat.mode, bytes}}
    end
  end

  @doc """
  The move did not happen: the agent's record says the first machine and its
  folder, no move is under way or kept, nothing is owed, and nothing of it is
  where it was going.
  """
  def put_back(id, ctx) do
    eventually(fn -> not match?(%{outcome: :going}, Agents.view(id).move) end, "it being over")
    agent = Agents.get(id)
    assert agent.machine_id == ctx.machine.id
    assert agent.folder == ctx.from
    assert Moves.kept(id) == nil
    nothing_there(ctx)
  end

  @doc "What a move that failed keeps on the new machine for the next try is not wanted."
  def let_go(id, ctx) do
    if left = Moves.left(id),
      do:
        Moves.put_back(%{
          "agent" => id,
          "from" => ctx.machine.id,
          "to" => ctx.second.id,
          "id" => left["move"]
        })
  end

  def nothing_there(ctx) do
    eventually(fn -> still_there(ctx) == [] end, "nothing of it being there", 800)
  rescue
    error ->
      IO.inspect(still_there(ctx), label: "still on the new machine")
      reraise error, __STACKTRACE__
  end

  defp still_there(ctx) do
    [
      owed: Enum.filter(Moves.owed(), &(hd(&1) == ctx.second.id)),
      under_way: LoopyardRunner.Pack.under_way(),
      going: LoopyardRunner.Pack.Away.left(),
      placed: File.exists?(ctx.to),
      found: Path.wildcard(Path.join(ctx.tmp, "**/.loopyard-*"), match_dot: true)
    ]
    |> Enum.reject(fn {_, it} -> it in [[], 0, false] end)
  end
end
