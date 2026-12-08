defmodule LoopyardWeb.VitalsPagesTest do
  # What agents take, on a machine's page and beside an agent, from the
  # runner's reports as they arrive over the real path.
  use Loopyard.Case, async: false
  use LoopyardWeb, :verified_routes

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @endpoint LoopyardWeb.Endpoint

  setup do
    {:ok, conn: Plug.Test.init_test_session(build_conn(), %{"name" => "Pat"})}
  end

  defp report(ctx, agent, fields) do
    proc =
      Map.merge(
        %{
          "id" => Agents.proc_id(Agents.get(agent.id)),
          "os_pid" => 4242,
          "exited" => false,
          "started_at" => System.system_time(:second) - 60,
          "rss_kb" => 204_800,
          "tree_rss_kb" => 491_520,
          "tree_procs" => 4,
          "tree_cpu" => 12.0
        },
        fields
      )

    Machines.vitals(ctx.machine.id, %{
      "load" => [2.0],
      "cpus" => 10,
      "cpu" => 150.0,
      "mem_total_kb" => 16_777_216,
      "mem_used_kb" => 8_388_608,
      "mem_available_kb" => 8_388_608,
      "procs" => [proc]
    })
  end

  test "a machine's page draws its half hour and each agent's", %{conn: conn} = ctx do
    agent = agent(ctx, %{"name" => "crunch"})
    {:ok, page, _html} = live(conn, ~p"/machines/#{ctx.machine.id}")
    refute has_element?(page, "#machine-vitals")

    report(ctx, agent, %{"tree_cpu" => 30.0})
    report(ctx, agent, %{})

    eventually(fn -> has_element?(page, "#machine-vitals #vitals-#{agent.id}") end, "the section")
    section = page |> element("#machine-vitals") |> render()
    assert section =~ "15% of 10 cores"
    assert section =~ "8.5 cores free"
    assert section =~ "8.0 GB of 16.0 GB"
    assert section =~ "8.0 GB available"
    assert section =~ "crunch"
    assert section =~ "12%"
    assert section =~ "480 MB"
    assert section =~ "4 processes"
    # A line per series, its highest and latest figure in its title.
    assert section =~ "Highest 30% · latest 12%"
    assert section =~ "<polyline"
    assert has_element?(page, ~s|#vitals-#{agent.id} a[href="/agents/#{agent.id}/process"]|)
  end

  test "beside an agent, one line says what it takes and where", %{conn: conn} = ctx do
    agent = agent(ctx, %{"name" => "crunch"})
    {:ok, view, _html} = live(conn, ~p"/agents/#{agent.id}")
    line = find_live_child(view, "agent-vitals-" <> agent.id)
    assert line
    refute render(line) =~ "CPU"

    report(ctx, agent, %{})

    eventually(
      fn -> render(line) =~ "CPU 12% · RAM 480 MB on #{ctx.machine.name}" end,
      "the agent's line"
    )

    # Its process ends: the line goes.
    report(ctx, agent, %{"exited" => true})
    eventually(fn -> not (render(line) =~ "CPU") end, "the line going")
  end

  test "the line's words" do
    alias LoopyardWeb.UI.Vitals
    now = %{now: true, cpu: 12.4, rss_kb: 491_520}
    assert Vitals.agent_line(now, "studio") == "CPU 12% · RAM 480 MB on studio"
    assert Vitals.agent_line(%{now | cpu: nil}, "studio") == "RAM 480 MB on studio"
    assert Vitals.agent_line(%{now | now: false}, "studio") == nil
    assert Vitals.agent_line(nil, "studio") == nil
  end
end
