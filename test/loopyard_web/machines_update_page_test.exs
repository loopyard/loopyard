defmodule LoopyardWeb.MachinesUpdatePageTest do
  # The Machines page while machines are brought up to date
  # (`Loopyard.Updates` with its real steps): each machine's one line, the
  # pass's line, and Update all machines. The machines that take this
  # server's program are attached as stand-in processes, so what a runner
  # is sent arrives in the test; the test's own machine runs real agents.
  use Loopyard.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Loopyard.{AgentVersions, Updates}

  @endpoint LoopyardWeb.Endpoint

  setup do
    downloads = Loopyard.path("downloads")
    File.mkdir_p!(downloads)
    served = Path.join(downloads, LoopyardRunner.Update.build_name())
    File.write!(served, "#!/bin/sh\nid=\"srv-B\"\nexit 0\n")
    on_exit(fn -> File.rm(served) end)

    was = Loopyard.Settings.get("agent_versions")
    on_exit(fn -> Loopyard.Settings.put("agent_versions", was) end)
    Loopyard.Settings.put("agent_versions", %{})

    {:ok, conn: Loopyard.TestSession.conn(build_conn())}
  end

  # A machine whose runner is a stand-in: what it is sent comes here as
  # `{name, term}`.
  defp stand_in(name, build \\ "run-A") do
    {machine, _link} = joined("#{name}-#{System.unique_integer([:positive])}")
    on_exit(fn -> Machines.remove(machine.id) end)
    test = self()

    runner =
      spawn(fn ->
        forward = fn forward ->
          receive do
            {:send, term} -> send(test, {name, term})
            _ -> :ok
          end

          forward.(forward)
        end

        forward.(forward)
      end)

    on_exit(fn -> Process.exit(runner, :kill) end)
    attach(machine, runner, build)
    Map.put(machine, :runner, runner)
  end

  defp attach(machine, runner, build, update \\ nil) do
    facts = %{"build" => build, "program" => LoopyardRunner.Update.build_name()}
    facts = if update, do: Map.put(facts, "update", update), else: facts
    :ok = Machines.attach(machine.id, runner, facts, [], :direct)
  end

  defp text(html),
    do:
      html
      |> String.replace(~r/<[^>]*>/, " ")
      |> String.replace("&#39;", "'")
      |> String.split()
      |> Enum.join(" ")

  defp row(view, machine),
    do: view |> element("#machine-software-#{machine.id}") |> render() |> text()

  defp pass_line(view), do: view |> element("#machines-pass-line") |> render() |> text()

  defp list(conn) do
    {:ok, view, _html} = live(conn, "/machines")
    view
  end

  # The one page they are all updated on, from the list's Software row.
  defp software(conn) do
    {:ok, view, _html} = live(conn, "/machines/software")
    view
  end

  test "the list says where each machine stands, and the pass in one line", ctx do
    behind = stand_in("behind")
    current = stand_in("current", "srv-B")
    view = list(ctx.conn)

    # A stand-in never says what it runs.
    assert row(view, behind) == "Behind: Loopyard srv-B. Waiting to hear what it runs"
    assert row(view, current) == "Up to date"
    assert row(view, ctx.machine) == "Up to date"
    assert pass_line(view) =~ ~r/^1 of \d+ machines is behind$/
    # Updating them all is on the page the Software row opens.
    refute has_element?(view, "#update-all")
    assert has_element?(view, ~s|a#to-software[href="/machines/software"]|)
    all = software(ctx.conn)
    assert all |> element("#update-all") |> render() =~ "Update all machines"

    assert all |> element("#software-machine-#{behind.id}") |> render() |> text() =~
             "Behind: Loopyard srv-B"

    # Nothing behind: nothing to press.
    attach(behind, behind.runner, "srv-B")
    eventually(fn -> row(view, behind) == "Up to date" end, "the row following")
    eventually(fn -> pass_line(view) =~ "machines are up to date" end, "the pass line following")
    eventually(fn -> not has_element?(all, "#update-all") end, "nothing to press")
  end

  test "a member sees the lines and cannot press" do
    stand_in("behind")

    {:ok, view, _} =
      live(Loopyard.TestSession.conn(build_conn(), "Ana", "member"), "/machines/software")

    assert render(view) =~ "Behind: Loopyard srv-B"
    refute has_element?(view, "#check-harnesses")
    refute has_element?(view, "button", "Pin")
    refute has_element?(view, "#update-all")
    render_hook(view, "update_all", %{})
    refute_receive {"behind", {:run_build, _, _, _, :now}}, 300
  end

  test "Update all machines over three: the second goes back, the first stays moved, the third is never asked",
       ctx do
    all = for name <- ~w(one two three), do: stand_in(name)
    # In the order the pass takes them.
    [first, second, third] =
      Enum.map(
        Enum.filter(Updates.Machine.order(), &(&1 in Enum.map(all, fn m -> m.id end))),
        fn id -> Enum.find(all, &(&1.id == id)) end
      )

    tag = fn m -> m.name |> String.split("-") |> hd() end
    view = list(ctx.conn)
    assert pass_line(view) =~ ~r/^3 of \d+ machines are behind$/

    all_page = software(ctx.conn)
    all_page |> element("#update-all") |> render_click()

    # The first is told to switch at once: it has no agent to stop.
    first_tag = tag.(first)
    assert_receive {^first_tag, {:run_build, "srv-B", _, _, :now}}, 2_000
    eventually(fn -> pass_line(view) =~ "Updating #{first.name}, " end, "the pass line")
    assert row(view, first) == "Updating to srv-B"
    assert row(view, second) == "Behind: Loopyard srv-B. Waiting for its turn after #{first.name}"
    refute has_element?(all_page, "#update-all")
    second_tag = tag.(second)
    refute_received {^second_tag, {:run_build, _, _, _, :now}}

    # It comes back on the build: proven, and the second takes its turn.
    attach(first, first.runner, "srv-B")
    assert_receive {^second_tag, {:run_build, "srv-B", _, _, :now}}, 5_000
    eventually(fn -> row(view, first) == "Up to date" end, "the first being up to date")

    # The second goes back from it.
    Machines.update(second.id, %{
      "state" => "failed",
      "build" => "srv-B",
      "from" => "run-A",
      "went_back" => true,
      "reason" => "it stopped before the server acknowledged it"
    })

    eventually(fn -> Updates.view().pass.state == :stopped end, "the pass stopping", 400)

    eventually(
      fn ->
        pass_line(view) =~ "Stopped at #{second.name}: Loopyard srv-B did not start there"
      end,
      "the pass line saying where it stopped"
    )

    assert pass_line(view) =~ ~r/\d of \d up to date; the rest were not touched$/
    assert view |> element("#machines-pass-line") |> render() =~ "text-brand-amber"
    assert row(view, first) == "Up to date"

    assert row(view, second) ==
             "Update failed, went back to run-A: it stopped before the server acknowledged it"

    assert row(view, third) =~ "Behind: Loopyard srv-B"
    third_tag = tag.(third)
    refute_received {^third_tag, {:run_build, _, _, _, :now}}
    Process.sleep(1_200)
    refute_received {^third_tag, {:run_build, _, _, _, :now}}

    # On its own page: why, and Try again; the pass can be pressed again.
    {:ok, page, _} = live(ctx.conn, "/machines/#{second.id}/software")
    assert page |> element("#machine-update-action") |> render() =~ "Try again"
    assert has_element?(all_page, "#update-all")
  end

  test "a machine with working agents: draining, switching, picking up, then up to date", ctx do
    for {key, ms} <- [
          # Longer than the test: only Stop now moves it on.
          update_finish_ms: 120_000,
          update_wind_ms: 1_500,
          update_interrupt_ms: 1_500,
          update_drain_ms: 4_000
        ] do
      Application.put_env(:loopyard, key, ms)
      on_exit(fn -> Application.delete_env(:loopyard, key) end)
    end

    old = claude_saying("2.1.346")

    here = fn versions ->
      acp = %{"versions" => %{"claude" => versions}}
      Machines.learned(ctx.machine.id, &Map.put(&1, "acp", acp))
      eventually(fn -> Machines.facts(ctx.machine.id)["acp"] == acp end)
    end

    here.(%{"2.1.346" => old})
    AgentVersions.released("claude", {:ok, "2.1.346"})
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "sub look around")

    eventually(
      fn -> Agents.status(Agents.get(agent.id))[:version] == "2.1.346" end,
      "the agent working",
      800
    )

    AgentVersions.released("claude", {:ok, "2.1.355"})
    view = list(ctx.conn)
    assert row(view, ctx.machine) == "Behind: Claude Code 2.1.355. Waiting for it to be fetched"

    # Whom it stops, and what goes with it, before it is confirmed.
    {:ok, page, _} = live(ctx.conn, "/machines/#{ctx.machine.id}/software")
    stops = page |> element("#machine-update-stops") |> render() |> text()

    assert stops =~
             ~r/^It stops .+, with its sub-agent “Look around”, running for \d+ s\. It carries on after\.$/

    assert page |> element("#machine-update-action") |> render() |> String.replace("&#39;", "'") =~
             "with its sub-agent “Look around”"

    assert software(ctx.conn) |> element("#update-all") |> render() =~
             "with its sub-agent “Look around”"

    page |> element("#machine-update-action", "Update") |> render_click()

    # Its turn is let finish first, and the page says so, with the one way
    # to skip the wait, here and on the machine's own page.
    eventually(
      fn -> row(view, ctx.machine) == "Letting 1 agent finish its turn" end,
      "letting it finish said"
    )

    assert pass_line(view) =~ "Updating #{ctx.machine.name}, "
    assert Agents.status(Agents.get(agent.id)).phase == :working
    all_page = software(ctx.conn)
    assert has_element?(all_page, "#update-stop-now", "Stop now")
    refute has_element?(all_page, "#update-all")
    {:ok, page, _} = live(ctx.conn, "/machines/#{ctx.machine.id}/software")
    assert has_element?(page, "#machine-update-action", "Stop now")

    all_page |> element("#update-stop-now") |> render_click()

    # Held, and the version not there yet.
    eventually(fn -> row(view, ctx.machine) == "Switching" end, "switching said", 600)

    here.(%{"2.1.346" => old, "2.1.355" => claude_saying("2.1.355")})

    eventually(
      fn ->
        Updates.look()
        row(view, ctx.machine) == "Up to date"
      end,
      "up to date said",
      600
    )

    eventually(
      fn -> Agents.status(Agents.get(agent.id))[:version] == "2.1.355" end,
      "the agent on the new version",
      800
    )

    # The machine's page has it all after, with who pressed it.
    {:ok, page, _} = live(ctx.conn, "/machines/#{ctx.machine.id}/software")
    past = page |> element("#machine-updates") |> render() |> text()
    assert past =~ "Today at" and past =~ "pressed by"
    assert past =~ "Took Claude Code 2.1.355."
    assert past =~ "stopped for an update of Claude Code to 2.1.355: it left a note."
    notes = for %{kind: :note, text: text} <- Agents.view(agent.id).items, do: text
    assert Enum.any?(notes, &(&1 =~ "Stopped for an update of Claude Code to 2.1.355."))
  end

  test "the agent's page: what is written while it is held says it goes after the update", ctx do
    for {key, ms} <- [update_finish_ms: 300, update_interrupt_ms: 1_500, update_drain_ms: 4_000] do
      Application.put_env(:loopyard, key, ms)
      on_exit(fn -> Application.delete_env(:loopyard, key) end)
    end

    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "slow build")
    eventually(fn -> Agents.status(Agents.get(agent.id)).phase == :working end, "working", 800)
    {:ok, :draining} = Agents.pause(agent.id)
    eventually(fn -> Agents.status(Agents.get(agent.id))[:update] == :held end, "held", 800)
    :ok = Agents.send_message(agent.id, "and one more thing")

    {:ok, view, _} = live(ctx.conn, "/agents/#{agent.id}")
    html = render(view)
    assert html =~ "and one more thing"
    assert html =~ "Sent after the update"
    refute html =~ "Send it now"

    assert LoopyardWeb.UI.Look.status_words(Agents.status(Agents.get(agent.id))) ==
             {"Updating", :quiet}

    :ok = Agents.pick_up(agent.id)

    eventually(
      fn -> not (render(view) =~ "Sent after the update") end,
      "the message going once it is picked up",
      800
    )
  end

  defp claude_saying(version) do
    path = Path.join(System.tmp_dir!(), "ly-page-claude-#{System.unique_integer([:positive])}")
    fake = Path.expand("../support/fake_claude", __DIR__)
    File.write!(path, "#!/bin/sh\nFAKE_CLAUDE_VERSION=#{version} exec '#{fake}' \"$@\"\n")
    File.chmod!(path, 0o755)
    on_exit(fn -> File.rm(path) end)
    path
  end
end
