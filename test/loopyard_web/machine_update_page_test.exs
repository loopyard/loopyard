defmodule LoopyardWeb.MachineUpdatePageTest do
  # A machine's page while it takes this server's build: its build in the
  # facts, and a line only while there is something to say, calm but for a
  # failure. Machines are attached as the test process, so what the page
  # sends a runner arrives here.
  use Loopyard.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @endpoint LoopyardWeb.Endpoint

  setup do
    {machine, _link} = joined("upd-#{System.unique_integer([:positive])}")
    on_exit(fn -> Machines.remove(machine.id) end)

    downloads = Loopyard.path("downloads")
    File.mkdir_p!(downloads)
    served = Path.join(downloads, LoopyardRunner.Update.build_name())
    File.write!(served, "#!/bin/sh\nid=\"srv-B\"\nexit 0\n")
    on_exit(fn -> File.rm(served) end)

    {:ok, conn: Loopyard.TestSession.conn(build_conn()), mac: machine}
  end

  defp attach(ctx, update) do
    facts = %{"build" => "run-A", "program" => LoopyardRunner.Update.build_name()}
    facts = if update, do: Map.put(facts, "update", update), else: facts
    :ok = Machines.attach(ctx.mac.id, self(), facts, [], :direct)
  end

  defp page(conn, ctx, part \\ "/software") do
    {:ok, view, _html} = live(conn, "/machines/#{ctx.mac.id}#{part}")
    view
  end

  defp line(view), do: view |> element("#machine-update-line") |> render() |> text()

  defp text(html),
    do:
      html
      |> String.replace(~r/<[^>]*>/, " ")
      |> String.replace("&#39;", "'")
      |> String.split()
      |> Enum.join(" ")

  test "its build is in what it is, and it is behind on this server's", ctx do
    attach(ctx, nil)
    view = page(ctx.conn, ctx)
    assert render(page(ctx.conn, ctx, "/settings")) =~ "run-A"
    assert line(view) == "Behind: Loopyard srv-B. Waiting to hear what it runs"
  end

  test "behind for a day, it is a line on an owner's Home, and on no member's", ctx do
    Application.put_env(:loopyard, :update_after_ms, 1_000)
    on_exit(fn -> Application.delete_env(:loopyard, :update_after_ms) end)
    attach(ctx, nil)
    {:ok, home, _} = live(ctx.conn, "/home")
    mine = "#home-behind-" <> ctx.mac.id

    eventually(
      fn ->
        Loopyard.Updates.look()
        has_element?(home, mine, "#{ctx.mac.name} is behind on Loopyard srv-B")
      end,
      "Home's line",
      400
    )

    assert has_element?(home, ~s|#{mine}[href="/machines/#{ctx.mac.id}"]|)

    {:ok, member, _} =
      live(Loopyard.TestSession.conn(build_conn(), "Ana", "member"), "/home")

    refute has_element?(member, "#home-behind")
  end

  test "taking it, and switching, are one calm line", ctx do
    attach(ctx, %{
      "state" => "taking",
      "build" => "srv-B",
      "done" => 1_048_576,
      "size" => 4_194_304
    })

    view = page(ctx.conn, ctx)
    assert line(view) == "Updating to srv-B (25%)"
    refute view |> element("#machine-update") |> render() =~ "text-brand-amber"
    refute has_element?(view, "#machine-update-action")

    attach(ctx, %{"state" => "switching", "build" => "srv-B"})
    assert line(page(ctx.conn, ctx)) == "Updating to srv-B"

    # Its agents held by keepers run on through it, and it says so then.
    attach(ctx, %{"state" => "switching", "build" => "srv-B", "kept" => 2})
    assert line(page(ctx.conn, ctx)) == "Updating to srv-B, its 2 agents kept running"
    attach(ctx, %{"state" => "switching", "build" => "srv-B", "kept" => 1})
    assert line(page(ctx.conn, ctx)) == "Updating to srv-B, its agent kept running"
    attach(ctx, %{"state" => "switching", "build" => "srv-B", "kept" => 0})
    assert line(page(ctx.conn, ctx)) == "Updating to srv-B"
  end

  test "trying the new build: the agents its vitals say are kept are said kept", ctx do
    attach(ctx, %{"state" => "trying", "build" => "srv-B"})
    row = &%{"id" => &1, "os_pid" => 1, "kept" => &2}
    Machines.vitals(ctx.mac.id, %{"procs" => [row.("a", true), row.("b", true)]})

    eventually(fn ->
      line(page(ctx.conn, ctx)) == "Updating to srv-B, its 2 agents kept running"
    end)

    # One no keeper holds would not have run on: it is not said for it.
    Machines.vitals(ctx.mac.id, %{"procs" => [row.("a", true), row.("b", false)]})
    eventually(fn -> line(page(ctx.conn, ctx)) == "Updating to srv-B, its agent kept running" end)
    Machines.vitals(ctx.mac.id, %{"procs" => []})
    eventually(fn -> line(page(ctx.conn, ctx)) == "Updating to srv-B" end)
  end

  test "waiting for agents: behind, with one Update that says what happens to them", ctx do
    attach(ctx, %{"state" => "waiting", "build" => "srv-B", "agents" => 2})
    view = page(ctx.conn, ctx)
    assert line(view) == "Behind: Loopyard srv-B. Waiting to hear what it runs"

    button = view |> element("#machine-update-action") |> render()
    assert button =~ "Update"
    refute button =~ "Update now"
    assert button =~ "Update #{ctx.mac.name}? No agent is running there."

    # With no agent of its own to stop, it is told to switch at once.
    view |> element("#machine-update-action") |> render_click()
    assert_receive {:send, {:run_build, "srv-B", sha, size, :now}}
    assert is_binary(sha) and is_integer(size)
    eventually(fn -> line(view) == "Updating to srv-B" end, "the page saying it is updating")
    # Nothing to press while it is on its way.
    refute has_element?(view, "#machine-update-action")
  end

  test "away while it switches: Updating, not Offline, until the new build attaches", ctx do
    runner = spawn(fn -> Process.sleep(:infinity) end)
    facts = %{"build" => "run-A", "program" => LoopyardRunner.Update.build_name()}
    :ok = Machines.attach(ctx.mac.id, runner, facts, [], :direct)
    Machines.update(ctx.mac.id, %{"state" => "switching", "build" => "srv-B", "kept" => 3})
    Process.exit(runner, :kill)

    eventually(
      fn -> Enum.find(Machines.list(), &(&1.machine.id == ctx.mac.id))[:switching] == "srv-B" end,
      "the machine remembered as switching while away"
    )

    view = page(ctx.conn, ctx, "")

    assert view |> element("#machine-switching") |> render() |> text() ==
             "Updating to srv-B, its 3 agents kept running."

    refute render(view) =~ "No runner is attached"

    attach(ctx, nil)
    refute has_element?(page(ctx.conn, ctx, ""), "#machine-switching")
  end

  test "failed and gone back: said in the warning tone, with Try again", ctx do
    attach(ctx, %{
      "state" => "failed",
      "build" => "srv-B",
      "from" => "run-A",
      "went_back" => true,
      "reason" => "it stopped before the server acknowledged it"
    })

    view = page(ctx.conn, ctx)

    assert line(view) ==
             "Update failed, went back to run-A: it stopped before the server acknowledged it"

    assert view |> element("#machine-update-line") |> render() =~ "text-brand-amber"

    view |> element("#machine-update-action", "Try again") |> render_click()
    assert_receive {:send, {:run_build, "srv-B", _sha, _size, :retry}}
  end

  test "refused before it was tried: still on the build it has", ctx do
    attach(ctx, %{
      "state" => "failed",
      "build" => "srv-B",
      "from" => "run-A",
      "went_back" => false,
      "reason" => "the program that arrived does not match the server's hash"
    })

    assert line(page(ctx.conn, ctx)) ==
             "Update failed, still on run-A: the program that arrived does not match the server's hash"
  end

  test "started by hand: ready for its next start, nothing to press", ctx do
    attach(ctx, %{"state" => "ready", "build" => "srv-B"})
    view = page(ctx.conn, ctx)
    assert line(view) =~ "takes it the next time its runner is started"
    refute has_element?(view, "#machine-update-action")
  end

  test "a member sees where it stands and cannot press", ctx do
    attach(ctx, %{"state" => "waiting", "build" => "srv-B", "agents" => 2})
    member = Loopyard.TestSession.conn(build_conn(), "Ana", "member")
    view = page(member, ctx)
    assert line(view) == "Behind: Loopyard srv-B. Waiting to hear what it runs"
    refute has_element?(view, "#machine-update-action")

    render_hook(view, "update", %{"id" => ctx.mac.id})
    refute_receive {:send, {:run_build, _, _, _, :now}}, 300
  end
end
