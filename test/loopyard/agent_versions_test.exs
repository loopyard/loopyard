defmodule Loopyard.AgentVersionsTest do
  use Loopyard.Case, async: false

  alias Loopyard.{AgentVersions, Machines}

  setup do
    was = Loopyard.Settings.get("agent_versions")
    on_exit(fn -> Loopyard.Settings.put("agent_versions", was) end)
    Loopyard.Settings.put("agent_versions", %{})
    :ok
  end

  test "versions that worked are kept newest first, and a hold goes back to the newest older one" do
    for v <- ["2.1.9", "2.1.10", "2.1.8"], do: AgentVersions.worked("codex", v)
    assert AgentVersions.info("codex").good == ["2.1.10", "2.1.9", "2.1.8"]
    # Nothing found by the server yet, nothing held: each machine its own.
    assert AgentVersions.fleet("codex") == nil

    # 2.2.0 did not start: held for every machine, which go back to 2.1.10.
    assert {:held, "2.1.10"} = AgentVersions.hold("codex", "2.2.0")
    assert %{fleet: "2.1.10", held: ["2.2.0"], pin: nil} = AgentVersions.info("codex")

    # And that did not start either: the version was not the problem.
    assert :released = AgentVersions.hold("codex", "2.1.10")
    assert %{fleet: nil, held: []} = AgentVersions.info("codex")
  end

  test "the version for every machine is the newest release, unless held" do
    AgentVersions.worked("claude", "2.1.346")
    assert :ok = AgentVersions.released("claude", {:ok, "2.1.354"})
    assert AgentVersions.fleet("claude") == "2.1.354"
    assert is_integer(AgentVersions.info("claude").checked)

    # A failed look keeps what was found before, and says why.
    AgentVersions.released("claude", {:error, "Anthropic's release server could not be reached."})
    assert %{fleet: "2.1.354", error: "Anthropic's" <> _} = AgentVersions.info("claude")

    # A release the maker pulled is gone back from with it.
    AgentVersions.released("claude", {:ok, "2.1.350"})
    assert AgentVersions.fleet("claude") == "2.1.350"
    AgentVersions.released("claude", {:ok, "2.1.354"})

    # 2.1.354 does not start: every machine back to 2.1.346.
    assert {:held, "2.1.346"} = AgentVersions.hold("claude", "2.1.354")
    assert AgentVersions.fleet("claude") == "2.1.346"

    # A newer release moves every machine on; the held one stays held.
    AgentVersions.released("claude", {:ok, "2.1.355"})
    assert AgentVersions.fleet("claude") == "2.1.355"

    # And that one failing is held too, not taken for the fallback failing.
    AgentVersions.worked("claude", "2.1.346")
    assert {:held, "2.1.346"} = AgentVersions.hold("claude", "2.1.355")
    assert AgentVersions.info("claude").held == ["2.1.355", "2.1.354"]
  end

  test "a pin the person chose is left alone, and names the version for every machine" do
    AgentVersions.worked("claude", "2.1.300")
    AgentVersions.released("claude", {:ok, "2.1.354"})
    AgentVersions.pin("claude", "2.1.340")
    assert AgentVersions.fleet("claude") == "2.1.340"
    assert :none = AgentVersions.hold("claude", "2.1.340")
    assert AgentVersions.pin("claude") == "2.1.340"
    AgentVersions.unpin("claude")
    assert AgentVersions.pin("claude") == nil
    assert AgentVersions.fleet("claude") == "2.1.354"
  end

  test "nothing older that worked: nothing to go back to, nothing held" do
    AgentVersions.worked("claude", "2.1.346")
    assert :none = AgentVersions.hold("claude", "2.1.346")
    assert :none = AgentVersions.hold("codex", "1.0.0")
    assert AgentVersions.info("claude").held == []
  end

  test "an automatic pin from before is read as a hold" do
    Loopyard.Settings.put("agent_versions", %{
      "claude" => %{
        "pin" => "2.1.300",
        "auto" => true,
        "from" => "2.1.400",
        "good" => ["2.1.300"]
      }
    })

    assert %{fleet: "2.1.300", pin: nil, held: ["2.1.400"]} = AgentVersions.info("claude")
  end

  test "before the server has looked, a version a machine has past the held one moves everyone on" do
    AgentVersions.worked("claude", "2.1.300")
    {:held, "2.1.300"} = AgentVersions.hold("claude", "2.1.400")
    refute AgentVersions.seen("claude", "2.1.400")
    assert AgentVersions.seen("claude", "2.1.401")
    assert AgentVersions.fleet("claude") == "2.1.401"
  end

  # --- Claude Code: stand-ins for each way a new version fails ---

  defp support(name), do: Path.expand("../support/#{name}", __DIR__)

  # Agents on the test machine run `claude_cmd` with no version asked for
  # (the new one, said to be 2.1.400), and the working stand-in at 2.1.300.
  defp claude_on_machine(ctx, new_version) do
    was = Application.get_env(:loopyard, :claude_cmd)
    Application.put_env(:loopyard, :claude_cmd, support(new_version))
    on_exit(fn -> Application.put_env(:loopyard, :claude_cmd, was) end)

    Machines.learned(ctx.machine.id, fn facts ->
      facts
      |> Map.put("claude", "2.1.400 (Claude Code)")
      |> Map.put("acp", %{"versions" => %{"claude" => %{"2.1.300" => support("fake_claude")}}})
    end)

    eventually(fn -> Machines.facts(ctx.machine.id)["claude"] == "2.1.400 (Claude Code)" end)
  end

  defp notes(id), do: for(%{text: t} = n when is_binary(t) <- items(id, :note), do: {n.tone, t})
  defp noted?(id, pattern), do: Enum.any?(notes(id), fn {_, t} -> t =~ pattern end)

  # One calm line: no alarm for an end that was handled.
  defp calm!(id),
    do: refute(Enum.any?(notes(id), fn {tone, _} -> tone == :error end), inspect(notes(id)))

  test "a new Claude Code that does not start: went back to the last that worked, said so, and works there",
       ctx do
    AgentVersions.worked("claude", "2.1.300")
    claude_on_machine(ctx, "fake_claude_broken")
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")

    eventually(fn -> said(agent.id) != [] end, "an answer on 2.1.300", 800)

    assert noted?(
             agent.id,
             "Claude Code 2.1.400 did not start. That's okay: every machine went back to 2.1.300"
           )

    assert %{fleet: "2.1.300", pin: nil, held: ["2.1.400"]} = AgentVersions.info("claude")
    calm!(agent.id)
    # Why, for whoever looks: what it said as it ended.
    assert Enum.any?(
             items(agent.id, :note),
             &(&1.detail && &1.detail =~ "this version is broken")
           )
  end

  test "a new Claude Code that ends seconds after it answered: went back", ctx do
    AgentVersions.worked("claude", "2.1.300")
    claude_on_machine(ctx, "fake_claude_exits")
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")

    eventually(fn -> said(agent.id) != [] end, "an answer on 2.1.300", 800)

    assert noted?(
             agent.id,
             "2.1.400 stopped seconds after it started. That's okay: every machine went back to 2.1.300"
           )

    assert AgentVersions.fleet("claude") == "2.1.300"
    calm!(agent.id)
  end

  test "a new Claude Code that starts and never answers: stopped, and went back", ctx do
    Application.put_env(:loopyard, :hello_ms, 400)
    on_exit(fn -> Application.delete_env(:loopyard, :hello_ms) end)
    AgentVersions.worked("claude", "2.1.300")
    claude_on_machine(ctx, "fake_claude_hangs")
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")

    eventually(fn -> said(agent.id) != [] end, "an answer on 2.1.300", 800)

    assert noted?(
             agent.id,
             "2.1.400 did not answer as it started. That's okay: every machine went back to 2.1.300"
           )

    calm!(agent.id)
  end

  # A stand-in Claude Code that says it is `version`.
  defp claude_saying(version) do
    path = Path.join(System.tmp_dir!(), "ly-fleet-claude-#{System.unique_integer([:positive])}")

    File.write!(
      path,
      "#!/bin/sh\nFAKE_CLAUDE_VERSION=#{version} exec '#{support("fake_claude")}' \"$@\"\n"
    )

    File.chmod!(path, 0o755)
    on_exit(fn -> File.rm(path) end)
    path
  end

  defp versions_here(ctx, versions) do
    Machines.learned(ctx.machine.id, fn facts ->
      Map.put(facts, "acp", %{"versions" => %{"claude" => versions}})
    end)

    eventually(fn ->
      get_in(Machines.facts(ctx.machine.id), ["acp", "versions", "claude"]) == versions
    end)
  end

  test "between turns, an agent on an older version moves to the one every machine runs, once",
       ctx do
    versions_here(ctx, %{"2.1.346" => claude_saying("2.1.346")})
    AgentVersions.released("claude", {:ok, "2.1.346"})
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")
    eventually(fn -> said(agent.id) != [] end, "an answer on 2.1.346", 800)
    before = Agents.get(agent.id).incarnation

    # Named, but not on the machine yet: nothing moves to a version a start
    # would not run.
    AgentVersions.released("claude", {:ok, "2.1.355"})
    :ok = Agents.send_message(agent.id, "again")
    eventually(fn -> length(said(agent.id)) >= 2 end, "the second answer", 800)
    [{pid, _}] = Registry.lookup(Loopyard.Agents.Registry, agent.id)
    send(pid, :minute)
    Process.sleep(300)
    assert Agents.get(agent.id).incarnation == before

    # Fetched: it moves after the next turn, and says what it came up on.
    versions_here(ctx, %{
      "2.1.346" => claude_saying("2.1.346"),
      "2.1.355" => claude_saying("2.1.355")
    })

    :ok = Agents.send_message(agent.id, "and again")

    eventually(
      fn -> noted?(agent.id, "Moving from Claude Code 2.1.346 to 2.1.355") end,
      "the move said",
      800
    )

    eventually(fn -> Agents.get(agent.id).incarnation == before + 1 end, "started again", 800)
    :ok = Agents.send_message(agent.id, "once more")

    eventually(
      fn -> noted?(agent.id, "Now on Claude Code 2.1.355.") end,
      "what it came up on",
      800
    )

    eventually(fn -> phase(agent.id) == :ready end)
    Process.sleep(300)
    assert Agents.get(agent.id).incarnation == before + 1
    assert Enum.count(notes(agent.id), fn {_, t} -> t =~ "Moving from" end) == 1
    calm!(agent.id)
  end

  test "an agent with a dev server open is not moved on a runner that would close it", ctx do
    versions_here(ctx, %{
      "2.1.346" => claude_saying("2.1.346"),
      "2.1.355" => claude_saying("2.1.355")
    })

    AgentVersions.released("claude", {:ok, "2.1.346"})
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")
    eventually(fn -> said(agent.id) != [] end, "an answer on 2.1.346", 800)
    before = Agents.get(agent.id).incarnation

    # A runner from before ports stayed with their agent.
    Machines.learned(ctx.machine.id, &Map.delete(&1, "ports_stay"))
    proc = Agents.proc_id(Agents.get(agent.id))
    Loopyard.Ports.from_runner(ctx.machine.id, {:port_opened, proc, 4567, %{}})
    eventually(fn -> Loopyard.Ports.for_agent(agent.id) != [] end, "the port")

    AgentVersions.released("claude", {:ok, "2.1.355"})
    :ok = Agents.send_message(agent.id, "again")
    eventually(fn -> length(said(agent.id)) >= 2 end, "the second answer", 800)
    [{pid, _}] = Registry.lookup(Loopyard.Agents.Registry, agent.id)
    send(pid, :minute)
    Process.sleep(500)
    assert Agents.get(agent.id).incarnation == before
    assert Loopyard.Ports.for_agent(agent.id) != []

    # One that keeps them: it moves.
    Machines.learned(ctx.machine.id, &Map.put(&1, "ports_stay", true))
    Process.sleep(100)
    send(pid, :minute)
    eventually(fn -> noted?(agent.id, "Moving from Claude Code 2.1.346 to 2.1.355") end, "", 800)
  end

  test "an agent never moves backwards, nor on a version it has not said", ctx do
    versions_here(ctx, %{
      "2.1.355" => claude_saying("2.1.355"),
      "2.1.356" => claude_saying("2.1.356")
    })

    # Running 2.1.356 while the maker names 2.1.355: it stays.
    AgentVersions.released("claude", {:ok, "2.1.356"})
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")
    eventually(fn -> said(agent.id) != [] end, "an answer", 800)
    before = Agents.get(agent.id).incarnation
    AgentVersions.released("claude", {:ok, "2.1.355"})
    :ok = Agents.send_message(agent.id, "again")
    eventually(fn -> length(said(agent.id)) >= 2 end, "the second answer", 800)
    Process.sleep(300)
    assert Agents.get(agent.id).incarnation == before
    refute noted?(agent.id, "Moving from")
    calm!(agent.id)
  end

  test "an agent whose CLI never says its version is left as it is", ctx do
    versions_here(ctx, %{
      "2.1.346" => support("fake_claude"),
      "2.1.355" => claude_saying("2.1.355")
    })

    AgentVersions.released("claude", {:ok, "2.1.346"})
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")
    eventually(fn -> said(agent.id) != [] end, "an answer", 800)
    before = Agents.get(agent.id).incarnation
    AgentVersions.released("claude", {:ok, "2.1.355"})
    :ok = Agents.send_message(agent.id, "again")
    eventually(fn -> length(said(agent.id)) >= 2 end, "the second answer", 800)
    Process.sleep(300)
    assert Agents.get(agent.id).incarnation == before
    calm!(agent.id)
  end

  test "a machine waits a long while for a new process: three minutes by default" do
    assert Loopyard.Agents.Server.hello_ms() == 180_000
  end

  # The scale of the next three: a first answer is waited for `ms` here,
  # as 180 s on a machine.
  defp slow_machine(ms \\ 1_200) do
    Application.put_env(:loopyard, :hello_ms, ms)
    on_exit(fn -> Application.delete_env(:loopyard, :hello_ms) end)
  end

  test "a slow start that answers late, but in time, is not gone back from", ctx do
    # It answers after 1.5 s of 2.25: 120 s of 180.
    slow_machine(2_250)
    AgentVersions.worked("claude", "2.1.300")
    claude_on_machine(ctx, "fake_claude_slow")
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")

    eventually(fn -> said(agent.id) != [] end, "an answer from the slow start", 800)
    assert AgentVersions.pin("claude") == nil
    refute noted?(agent.id, "went back")
  end

  test "a start that says things but never answers is waited for, then said plainly, never gone back from",
       ctx do
    slow_machine()
    AgentVersions.worked("claude", "2.1.300")
    claude_on_machine(ctx, "fake_claude_chatty")
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")

    eventually(
      fn -> noted?(agent.id, "is still starting on this machine") end,
      "the calm line",
      800
    )

    eventually(fn -> noted?(agent.id, "has not answered") end, "the plain line", 800)
    assert noted?(agent.id, "Nothing was rolled back")
    assert AgentVersions.pin("claude") == nil
    refute noted?(agent.id, "went back")
  end

  test "a process the runner stops in its first seconds is not counted against its version",
       ctx do
    AgentVersions.worked("claude", "2.1.300")
    claude_on_machine(ctx, "fake_claude")
    agent = agent(ctx)
    # A turn that does not end: the version is not yet proven.
    :ok = Agents.send_message(agent.id, "slow down")
    eventually(fn -> phase(agent.id) == :working end, "the turn", 800)

    # The runner stops it itself (a restart, a build switch, the machine
    # going down), not the mothership.
    LoopyardRunner.Proc.stop(Agents.proc_id(Agents.get(agent.id)))

    # Stopped under its work, it is started again, on the same version.
    eventually(fn -> noted?(agent.id, "started it again") end, "the pick up", 800)
    eventually(fn -> phase(agent.id) == :ready end, "the end", 800)
    assert AgentVersions.pin("claude") == nil
    refute noted?(agent.id, "went back")
  end

  test "an account that cannot sign in changes no version", ctx do
    AgentVersions.worked("claude", "2.1.300")
    claude_on_machine(ctx, "fake_claude_signin")
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")

    eventually(fn -> noted?(agent.id, "could not sign in") end, "the line", 800)
    assert noted?(agent.id, "goes on by itself once the account is signed in")
    assert AgentVersions.pin("claude") == nil
    refute noted?(agent.id, "went back")
  end

  test "an agent that will not come up on any version goes back once, then lets the pin go",
       ctx do
    AgentVersions.worked("claude", "2.1.300")
    agent = agent(ctx)

    was = Application.get_env(:loopyard, :claude_cmd)
    Application.put_env(:loopyard, :claude_cmd, support("fake_claude_broken"))
    on_exit(fn -> Application.put_env(:loopyard, :claude_cmd, was) end)

    :ok = Agents.send_message(agent.id, "hello")

    # It went back, tried there (the stand-in is broken at every version),
    # and let the pin go again: the version was not what was wrong.
    eventually(
      fn -> noted?(agent.id, "did not start either") end,
      "the second note",
      # Two starts, each ending, and the record of each: slow on a busy machine.
      800
    )

    assert noted?(agent.id, "went back to 2.1.300")
    assert AgentVersions.pin("claude") == nil
    # Never in a loop: two starts, and it waits for the next message.
    Process.sleep(500)
    assert length(for %{text: "Started" <> _} <- items(agent.id, :note), do: 1) <= 2
  end

  test "a Claude Code version gone from the machine is fetched again; when that fails it says so",
       ctx do
    AgentVersions.pin("claude", "2.1.300")

    # The machine says it has 2.1.300 at a path that is no longer there,
    # and installs run a program that fails, as one with no network would.
    Machines.learned(ctx.machine.id, fn facts ->
      Map.put(facts, "acp", %{
        "command" => "/bin/sh",
        "args" => [
          "-c",
          "echo 'Claude Code 2.1.300 could not be fetched: Anthropic'\"'\"'s release server could not be reached.'; exit 1",
          "acp"
        ],
        "versions" => %{"claude" => %{"2.1.300" => "/nonexistent/claude/2.1.300/claude"}}
      })
    end)

    eventually(fn -> Machines.facts(ctx.machine.id)["acp"]["versions"] end)
    was = Application.get_env(:loopyard, :claude_cmd)
    Application.delete_env(:loopyard, :claude_cmd)
    on_exit(fn -> Application.put_env(:loopyard, :claude_cmd, was) end)

    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")

    eventually(
      fn -> noted?(agent.id, "could not be installed on this machine") end,
      "the line",
      800
    )

    assert noted?(agent.id, "had gone from this machine. Fetching it again")
    assert noted?(agent.id, "release server could not be reached")
    assert AgentVersions.pin("claude") == "2.1.300"
    calm!(agent.id)
  end

  # --- Codex: the same going back, through the real ACP bridge ---

  # The runner's ACP bridge as a program of its own, with Loopyard's tools
  # in `dir` (versions of codex-acp as stand-ins) and `bin` first on the PATH.
  defp codex_on_machine(ctx, versions, bin \\ nil) do
    dir = Path.join(System.tmp_dir!(), "ly-codex-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(dir) end)

    paths =
      for {v, script} <- versions, into: %{} do
        program = Path.join([dir, "codex-acp", v, "node_modules", ".bin", "codex-acp"])
        File.mkdir_p!(Path.dirname(program))
        File.write!(program, "#!/bin/sh\nexec /bin/sh #{support(script)} \"$@\"\n")
        File.chmod!(program, 0o755)
        {v, program}
      end

    # Rolled forward today already: nothing is fetched in the background.
    File.mkdir_p!(Path.join(dir, "codex-acp"))
    File.touch!(Path.join([dir, "codex-acp", ".checked"]))

    # Never the accounts' homes of whoever runs the tests.
    code =
      ~s|[dir \| rest] = System.argv(); | <>
        ~s|Application.put_env(:loopyard_runner, :tools_dir, dir); | <>
        ~s|Application.put_env(:loopyard_runner, :claude_versions_dir, dir <> "/none"); | <>
        ~s|Application.put_env(:loopyard_runner, :state_dir, dir <> "/state"); | <>
        ~s|System.halt(LoopyardRunner.Acp.main(rest))|

    bridge = %{
      "command" => System.find_executable("elixir"),
      "args" => [
        "--erl",
        "+S 2:2",
        "-pa",
        Application.app_dir(:loopyard_runner, "ebin"),
        "-e",
        code,
        "--",
        dir
      ],
      "env" => if(bin, do: %{"PATH" => bin <> ":" <> System.get_env("PATH")}, else: %{}),
      "versions" => %{"codex-acp" => paths}
    }

    Machines.learned(ctx.machine.id, &Map.put(&1, "acp", bridge))
    eventually(fn -> Machines.facts(ctx.machine.id)["acp"] == bridge end)

    {:ok, account} = Accounts.add_codex("Codex", "sk-proj-" <> String.duplicate("x", 40))
    on_exit(fn -> Accounts.remove(account.id) end)
    agent(ctx, %{"account_id" => account.id})
  end

  test "a new Codex that does not start: went back to the last that worked, said so, and works there",
       ctx do
    AgentVersions.worked("codex", "2.16.1")

    agent =
      codex_on_machine(ctx, [{"2.16.1", "fake_codex_session"}, {"2.17.0", "fake_codex_broken"}])

    :ok = Agents.send_message(agent.id, "hello")

    eventually(fn -> Agents.summary(agent.id).session.ready end, "the session on 2.16.1", 1200)

    assert noted?(
             agent.id,
             "Codex 2.17.0 did not start. That's okay: every machine went back to 2.16.1"
           )

    assert %{fleet: "2.16.1", held: ["2.17.0"]} = AgentVersions.info("codex")
    calm!(agent.id)
  end

  test "a Codex account that cannot sign in changes no version", ctx do
    AgentVersions.worked("codex", "2.16.1")

    agent =
      codex_on_machine(ctx, [{"2.16.1", "fake_codex_session"}, {"2.17.0", "fake_codex_signin"}])

    :ok = Agents.send_message(agent.id, "hello")

    eventually(fn -> noted?(agent.id, "could not sign in") end, "the line", 1200)
    assert AgentVersions.pin("codex") == nil
    refute noted?(agent.id, "went back")
  end

  test "a Codex version that cannot be fetched on the machine changes nothing, and says so",
       ctx do
    AgentVersions.worked("codex", "2.16.1")
    {:held, "2.16.1"} = AgentVersions.hold("codex", "2.17.0")

    # 2.16.1 has gone from the machine, and npm cannot reach its registry.
    bin = Path.join(System.tmp_dir!(), "ly-npm-#{System.unique_integer([:positive])}")
    File.mkdir_p!(bin)
    on_exit(fn -> File.rm_rf!(bin) end)
    File.write!(Path.join(bin, "node"), "#!/bin/sh\necho v22.1.0\n")
    File.write!(Path.join(bin, "npm"), "#!/bin/sh\necho 'npm error code ENOTFOUND' >&2\nexit 1\n")
    for f <- ~w(node npm), do: File.chmod!(Path.join(bin, f), 0o755)

    agent = codex_on_machine(ctx, [{"2.17.0", "fake_codex_broken"}], bin)
    :ok = Agents.send_message(agent.id, "hello")

    eventually(fn -> noted?(agent.id, "could not be fetched") end, "the line", 1200)
    assert noted?(agent.id, "Codex 2.16.1 is not on this machine and could not be fetched")
    assert %{fleet: "2.16.1", held: ["2.17.0"]} = AgentVersions.info("codex")
    calm!(agent.id)
  end

  test "two agents ending on the same new version both go to the one version gone back to" do
    AgentVersions.worked("codex", "2.16.1")
    assert {:held, "2.16.1"} = AgentVersions.hold("codex", "2.17.0")
    assert {:held, "2.16.1"} = AgentVersions.hold("codex", "2.17.0")
    assert AgentVersions.fleet("codex") == "2.16.1"
    # Only the one gone back to failing lets the hold go.
    assert :released = AgentVersions.hold("codex", "2.16.1")
  end

  test "why an agent ended: the account, the machine, or the version" do
    assert AgentVersions.cause(77, "") == :account
    assert AgentVersions.cause(69, "") == :fetch
    assert AgentVersions.cause(1, "Invalid API key · Please run /login") == :account
    assert AgentVersions.cause(1, "OAuth token has expired") == :account
    assert AgentVersions.cause(3, "segmentation fault") == :version
    assert AgentVersions.tried("Running codex-acp 2.17.0.\nboom") == "2.17.0"
    assert AgentVersions.tried("boom") == nil
  end

  test "the version an agent says it is, as it starts, is read from its record" do
    for m <- [
          %{"type" => "system", "subtype" => "init", "claude_code_version" => "2.1.329"},
          %{"type" => "system", "subtype" => "init", "agent_version" => "2.16.0"}
        ] do
      {_reader, ops} =
        Loopyard.Inference.Reader.read(%Loopyard.Inference.Reader{}, %{"k" => "out", "m" => m})

      assert Enum.any?(ops, &match?({:version, _}, &1))
    end
  end
end
