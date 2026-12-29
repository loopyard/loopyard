defmodule LoopyardWeb.MovePagesTest do
  # Continuing an agent on another machine, as the pages show it: the
  # summary before Move, and the steps on the agent's page after.
  use Loopyard.Case, async: false

  use LoopyardWeb, :verified_routes

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Loopyard.Inference.Handoff

  @endpoint LoopyardWeb.Endpoint

  setup ctx do
    tmp =
      LoopyardRunner.Roots.real(
        Path.join(System.tmp_dir!(), "ly-move-pages-#{System.unique_integer([:positive])}")
      )

    File.mkdir_p!(tmp)
    on_exit(fn -> File.rm_rf(tmp) end)
    {second, link} = joined("second-#{System.unique_integer([:positive])}")
    proxy = start_supervised!({Loopyard.CutProxy, link[:link]}, id: :proxy)
    link = Keyword.merge(link, name: :second_link, link: Loopyard.CutProxy.address(proxy))
    start_supervised!({LoopyardRunner.Link, link}, id: :second)
    eventually(fn -> Machines.attached?(second.id) end)
    on_exit(fn -> Machines.remove(second.id) end)

    from = Path.join(tmp, "old/shop")
    File.mkdir_p!(Path.join(from, "lib"))
    File.write!(Path.join(from, "lib/shop.ex"), "defmodule Shop do\nend\n")

    {:ok,
     Map.merge(ctx, %{
       conn: Loopyard.TestSession.conn(build_conn()),
       tmp: tmp,
       second: second,
       proxy: proxy,
       from: from,
       to: Path.join(tmp, "new/shop")
     })}
  end

  defp planned(sheet),
    do:
      eventually(
        fn -> has_element?(sheet, "#move-checks") or has_element?(sheet, "#move-problem") end,
        "the move worked out"
      )

  test "the agent's page offers the move, and the sheet lists the machines",
       %{conn: conn} = ctx do
    agent = agent(ctx, %{"folder" => ctx.from, "name" => "shop"})
    {offline, _link} = joined("asleep-#{System.unique_integer([:positive])}")
    on_exit(fn -> Machines.remove(offline.id) end)

    {:ok, page, _html} = live(conn, ~p"/agents/#{agent.id}")

    assert has_element?(
             page,
             ~s|a[href="/agents/#{agent.id}/move"]|,
             "Continue on another machine"
           )

    {:ok, sheet, html} = live(conn, ~p"/agents/#{agent.id}/move")
    assert has_element?(sheet, ~s|#move-sheet[data-shell-present="sheet"]|)
    assert has_element?(sheet, ~s|[data-machine="#{ctx.second.id}"] button|, ctx.second.name)
    # One that cannot take it is listed with why, and cannot be chosen.
    assert has_element?(sheet, ~s|[data-machine="#{offline.id}"]|, "It is offline.")
    refute has_element?(sheet, ~s|[data-machine="#{offline.id}"] button|)
    # Where it is now is not a place to move it to.
    refute has_element?(sheet, ~s|[data-machine="#{ctx.machine.id}"]|)
    refute html =~ "—"
  end

  test "the summary: from, to, what goes, the checks, and one Move", %{conn: conn} = ctx do
    agent = agent(ctx, %{"folder" => ctx.from, "name" => "shop"})
    {:ok, sheet, _html} = live(conn, ~p"/agents/#{agent.id}/move")
    sheet |> element(~s|[data-machine="#{ctx.second.id}"] button|) |> render_click()
    planned(sheet)

    # Both machines share this disk, so the same path is the folder itself:
    # said as a problem, and Move cannot be pressed.
    assert has_element?(sheet, ~s|#move-checks [data-check="false"]|, "is there already")
    assert has_element?(sheet, "#move-go[disabled]")

    # Another path there is looked at again.
    sheet |> form("#move-path", %{path: ctx.to}) |> render_submit()

    eventually(
      fn -> has_element?(sheet, "#move-go:not([disabled])") end,
      "the move allowed at a free path"
    )

    html = render(sheet)
    assert html =~ ctx.machine.name and html =~ ctx.second.name
    assert html =~ ctx.from
    assert has_element?(sheet, ~s|#move-path input[value="#{ctx.to}"]|)
    assert has_element?(sheet, "#move-goes", "The folder, whole, as it is")
    assert has_element?(sheet, ~s|#move-checks [data-check="true"]|, "It fits")
    refute has_element?(sheet, ~s|#move-checks [data-check="false"]|)
    # One project: nothing to choose from.
    refute has_element?(sheet, "#move-projects")
    refute html =~ "—"
    # Nothing has changed yet.
    refute File.exists?(ctx.to)
    assert Agents.get(agent.id).machine_id == ctx.machine.id
  end

  test "a start folder holding several projects lists them, the ones worked in chosen",
       %{conn: conn} = ctx do
    org = Path.join(ctx.tmp, "old/org")

    for name <- ~w(api web docs) do
      File.mkdir_p!(Path.join([org, name, ".git"]))
      File.write!(Path.join([org, name, "README"]), name)
    end

    agent = agent(ctx, %{"folder" => org, "name" => "wide"})
    target = Path.join(ctx.tmp, "new/org")

    {:ok, sheet, _html} = live(conn, ~p"/agents/#{agent.id}/move?to=#{ctx.second.id}")
    planned(sheet)
    sheet |> form("#move-path", %{path: target}) |> render_submit()
    eventually(fn -> has_element?(sheet, "#move-projects") end, "the list of projects")

    for name <- ~w(api web docs),
        do: assert(has_element?(sheet, ~s|#move-projects [data-project="#{name}"]|))

    # It wrote in none of them, so none is chosen until the person does.
    refute has_element?(sheet, "#move-projects input[checked]")
    sheet |> form("#move-projects", %{"chosen" => ["", "api"]}) |> render_change()

    eventually(
      fn ->
        has_element?(sheet, ~s|[data-project="api"] input[checked]|) and
          not has_element?(sheet, ~s|[data-project="web"] input[checked]|)
      end,
      "the chosen project kept"
    )
  end

  test "Move: the steps are on the agent's page as they happen, and stay until put away",
       %{conn: conn} = ctx do
    # From the second machine to the first (see moves_test: an agent is
    # only seen running on the first here).
    agent = agent(ctx, %{"folder" => ctx.from, "name" => "shop", "machine_id" => ctx.second.id})
    {:ok, page, _html} = live(conn, ~p"/agents/#{agent.id}")
    refute has_element?(page, "#move-steps")

    {:ok, sheet, _html} = live(conn, ~p"/agents/#{agent.id}/move?to=#{ctx.machine.id}")
    planned(sheet)
    sheet |> form("#move-path", %{path: ctx.to}) |> render_submit()
    eventually(fn -> has_element?(sheet, "#move-go:not([disabled])") end, "the move allowed")
    sheet |> element("#move-go") |> render_click()

    eventually(
      fn -> has_element?(page, ~s|#move-steps[data-move="done"]|) end,
      "the finished move on the agent's page"
    )

    assert has_element?(page, "#move-steps h2", "Continued on #{ctx.machine.name}")
    assert has_element?(page, ~s|#move-steps [data-step="pack"][data-state="done"]|)
    assert has_element?(page, ~s|#move-steps [data-step="place"][data-state="done"]|)
    # Nothing was running, so there was nothing to finish or to start.
    assert has_element?(
             page,
             ~s|#move-steps [data-step="finish"][data-state="skipped"]|,
             "It was not working."
           )

    refute has_element?(page, "#move-cancel")

    eventually(
      fn -> render(page) =~ "Continued on #{ctx.machine.name}." end,
      "the line in the conversation"
    )

    assert File.read!(Path.join(ctx.to, "lib/shop.ex")) ==
             File.read!(Path.join(ctx.from, "lib/shop.ex"))

    # Opened again, it is still there; put away, it is gone and the line stays.
    {:ok, again, _html} = live(conn, ~p"/agents/#{agent.id}")
    assert has_element?(again, ~s|#move-steps[data-move="done"]|)
    refute again |> element("#move-steps") |> render() =~ "—"
    again |> element("#move-seen") |> render_click()
    eventually(fn -> not has_element?(again, "#move-steps") end, "the steps put away")
    assert render(again) =~ "Continued on #{ctx.machine.name}."
  end

  test "a move that fails says what happened and what was put back", %{conn: conn} = ctx do
    agent = agent(ctx, %{"folder" => ctx.from, "name" => "shop", "machine_id" => ctx.second.id})
    plan = Agents.move_plan(agent.id, ctx.machine.id, %{"path" => ctx.to})
    assert plan["ok"]
    # The path is taken between the summary and the move.
    File.mkdir_p!(ctx.to)
    File.write!(Path.join(ctx.to, "mine"), "kept")
    assert :ok = Agents.move_machine(agent.id, plan)

    {:ok, page, _html} = live(conn, ~p"/agents/#{agent.id}")

    eventually(
      fn -> has_element?(page, ~s|#move-steps[data-move="failed"]|) end,
      "the failed move on the agent's page"
    )

    assert has_element?(page, "#move-steps h2", "Not moved to #{ctx.machine.name}")
    assert has_element?(page, ~s|#move-steps [data-state="failed"]|)
    assert has_element?(page, "#move-steps [role=status]")
    assert Agents.get(agent.id).machine_id == ctx.second.id
    assert File.ls!(ctx.to) == ["mine"]
  end

  test "a machine that goes away meanwhile is waited for: said in the step that waits, with Cancel",
       %{conn: conn} = ctx do
    File.write!(Path.join(ctx.from, "big"), :crypto.strong_rand_bytes(20_000_000))
    agent = agent(ctx, %{"folder" => ctx.from, "name" => "shop", "machine_id" => ctx.second.id})
    plan = Agents.move_plan(agent.id, ctx.machine.id, %{"path" => ctx.to})
    assert plan["ok"]
    {:ok, page, _html} = live(conn, ~p"/agents/#{agent.id}")
    # In the middle of it, however fast it goes.
    Loopyard.CutProxy.cut_after(ctx.proxy, 6_000_000)
    assert :ok = Agents.move_machine(agent.id, plan)

    said = "Waiting for #{ctx.second.name}. It goes on from here by itself."

    eventually(fn -> has_element?(page, "#move-line", said) end, "the wait on the agent's page")

    # Said once, and short in the step that waits; nothing of it is a warning.
    assert has_element?(page, ~s|#move-steps [data-state="live"]|, "Waiting for")
    assert length(String.split(render(page), said)) == 2
    refute has_element?(page, ~s|#move-steps [data-state="failed"]|)
    assert has_element?(page, "#move-steps button", "Cancel")

    page |> element("#move-steps button", "Cancel") |> render_click()

    eventually(
      fn -> has_element?(page, ~s|#move-steps[data-move="failed"]|) end,
      "the move put back"
    )

    assert Agents.get(agent.id).machine_id == ctx.second.id
    refute File.exists?(ctx.to)
  end

  test "what the agent is told on arrival" do
    same = Handoff.arrival_prompt(:idle, "mini", "studio", "~/shop", "~/shop")
    assert same =~ "you now run on studio (you were on mini)"
    assert same =~ "Your folder is ~/shop, the same path as before."
    assert same =~ "copied as they were"

    assert same =~
             "Tools, runtimes, dependencies, services, environment variables and absolute paths may differ"

    assert same =~ "check that what the work needs is present and set up what is missing"
    assert same =~ "If something that worked before fails, the move is a likely cause."
    refute same =~ "—"
    # Short: a few lines, not a page.
    assert String.length(same) < 700

    moved =
      Handoff.arrival_prompt(:drained, "mini", "studio", "~/shop", "~/work/shop", ["mix test"])

    assert moved =~ "Your folder is now ~/work/shop; it was ~/shop"
    assert moved =~ "ended with the move: mix test."
    assert moved =~ "continue from your note above"

    assert Handoff.arrival_prompt(:cut, "a", "b", "/x", "/x") =~ "stopped part-way"
    assert Handoff.stayed_prompt("studio", true) =~ "the move to studio did not happen"
    assert Handoff.drain_prompt(:machine) =~ "machine"
  end
end
