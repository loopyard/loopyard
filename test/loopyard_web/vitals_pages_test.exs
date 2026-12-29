defmodule LoopyardWeb.VitalsPagesTest do
  # What agents take, on a machine's page and beside an agent, from the
  # runner's reports as they arrive over the real path.
  use Loopyard.Case, async: false
  use LoopyardWeb, :verified_routes

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @endpoint LoopyardWeb.Endpoint

  setup do
    {:ok, conn: Loopyard.TestSession.conn(build_conn())}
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
      "disk_total_kb" => 976_562_500,
      "disk_free_kb" => 390_625_000,
      "procs" => [proc]
    })
  end

  test "each core is a strip of its half hour, rose only where held high for five minutes",
       %{conn: conn} = ctx do
    now = Loopyard.now()

    # Core 1 held at 97% for six minutes; core 2 at 100% only now; the sum,
    # 2.3 cores of 3, and a load of 40 are never coloured.
    for i <- 36..0//-1 do
      Loopyard.Vitals.record(
        ctx.machine.id,
        %{
          "load" => [40.0],
          "cpus" => 3,
          "cpu" => 230.0,
          "per_cpu" => [97, if(i == 0, do: 100, else: 20), 13],
          "procs" => []
        },
        now - i * 10_000
      )
    end

    :sys.get_state(Loopyard.Vitals)
    {:ok, page, _html} = live(conn, ~p"/machines/#{ctx.machine.id}/cpu")

    # The cores are the CPU chart: no line for the sum.
    refute page |> element("#machine-cpu") |> render() =~ "<path"
    assert has_element?(page, ~s|#machine-cpu #machine-cores|)

    assert has_element?(page, ~s|#machine-cores li[data-core="1"][data-hot]|, "97%")
    assert has_element?(page, ~s|#machine-cores li[data-core="2"]:not([data-hot])|, "100%")
    assert has_element?(page, ~s|#machine-cores li[data-core="3"]:not([data-hot])|, "13%")

    core1 = page |> element(~s|#machine-cores li[data-core="1"]|) |> render()
    core2 = page |> element(~s|#machine-cores li[data-core="2"]|) |> render()
    assert core1 =~ "Core 1: 97%, 97% over five minutes, held over 90% for"
    assert core1 =~ "var(--hot)"
    # Rose from where the six minutes began, not only from five minutes in.
    [from] =
      Regex.run(~r/var\(--hot\) \d+%,transparent\) ([\d.]+)%/, core1, capture: :all_but_first)

    assert String.to_float(from) <= 81.0
    refute core2 =~ "var(--hot)"
    assert core2 =~ "var(--core)"
    assert has_element?(page, "#machine-cores", "Held over 90% for five minutes")

    # Only the held core is rose; the heading's figure for the sum is not.
    refute page |> element("#machine-cpu h2") |> render() =~ "rose"
    refute page |> element("#machine-cpu .text-hero") |> render() =~ "rose"
  end

  test "a machine's page says its state once, beside its name", %{conn: conn} = ctx do
    {:ok, _page, html} = live(conn, ~p"/machines/#{ctx.machine.id}")
    words = Regex.scan(~r/>\s*(Attached|Offline)\s*</, html) |> length()
    assert words == 1, "the state is said #{words} times"
  end

  test "a machine's page draws its half hour and each agent's", %{conn: conn} = ctx do
    agent = agent(ctx, %{"name" => "crunch"})
    {:ok, page, _html} = live(conn, ~p"/machines/#{ctx.machine.id}/cpu")
    refute has_element?(page, "#machine-vitals")

    report(ctx, agent, %{"tree_cpu" => 30.0})
    report(ctx, agent, %{})

    # Both reports are casts: the page is read once the second has landed.
    eventually(
      fn ->
        has_element?(page, ~s|#users-cpu a[href="/agents/#{agent.id}/process"]|) and
          page |> element("#machine-cpu") |> render() =~ "1.2%"
      end,
      "the agents, from both reports"
    )

    # CPU over the half hour, as a share of the whole machine: the agents'
    # part of it, and the rest.
    cpu = page |> element("#machine-cpu") |> render()
    assert cpu =~ "15%"
    assert cpu =~ "of 10 cores"
    assert cpu =~ "Agents"
    assert cpu =~ "1.2%"
    assert cpu =~ "Idle"
    assert cpu =~ "highest 15%, latest 15%"
    # Paths, however many reports: one for the line and one for the area a run.
    assert cpu =~ "<path"

    {:ok, mem_page, _html} = live(conn, ~p"/machines/#{ctx.machine.id}/memory")
    memory = mem_page |> element("#machine-memory") |> render()
    assert memory =~ "8.0 GB"
    assert memory =~ "of 16 GB"
    assert memory =~ "480 MB"
    assert memory =~ "Free"

    {:ok, disk_page, _html} = live(conn, ~p"/machines/#{ctx.machine.id}/disk")
    disk = disk_page |> element("#machine-disk") |> render()
    assert disk =~ "600 GB"
    assert disk =~ "of 1 TB"
    assert disk =~ "400 GB"
    assert disk =~ "Capacity"
    # The drill-down's figures say their share too.
    assert disk =~ "60%"
    assert disk =~ "40%"

    # What is using it, by CPU and by memory, each agent with its half hour.
    by_cpu = page |> element("#users-cpu") |> render()
    assert by_cpu =~ "crunch"
    assert by_cpu =~ "12% of a core"
    assert by_cpu =~ "Everything else"
    assert by_cpu =~ "<polyline"
    by_memory = mem_page |> element("#users-memory") |> render()
    assert by_memory =~ "480 MB"
    assert by_memory =~ "4 processes"
    assert has_element?(mem_page, ~s|#users-memory a[href="/agents/#{agent.id}/process"]|)

    # The machine itself, as its runner said it, over a row for each part.
    {:ok, page, _html} = live(conn, ~p"/machines/#{ctx.machine.id}")

    for {id, part, figure} <- [
          {"to-cpu", "cpu", "15%"},
          {"to-memory", "memory", "8.0 GB"},
          {"to-disk", "disk", "600 GB"},
          {"to-agents", "agents", "1"}
        ] do
      row = ~s|a[data-shell="push"][href="/machines/#{ctx.machine.id}/#{part}"]|
      assert has_element?(page, "#machine-parts ##{id}", figure), id
      assert has_element?(page, "#machine-parts #{row}"), part
    end

    portrait = fn -> page |> element("#machine-portrait") |> render() end
    eventually(fn -> portrait.() =~ "1 running" end, "the agent running")
    assert portrait.() =~ "4 processes under them"
    assert portrait.() =~ "16 GB"
    assert portrait.() =~ "1 TB"

    # Nothing is strained here; a maxed machine says so on the row itself.
    refute page |> element("#machine-now") |> render() =~ "rose"

    Loopyard.Vitals.record(ctx.machine.id, %{
      "cpus" => 10,
      "cpu" => 980.0,
      "mem_total_kb" => 16_777_216,
      "mem_used_kb" => 8_388_608,
      "procs" => []
    })

    :sys.get_state(Loopyard.Vitals)
    {:ok, maxed, _html} = live(conn, ~p"/machines/#{ctx.machine.id}")
    assert maxed |> element("#machine-now li:first-child") |> render() =~ "rose"
    refute maxed |> element("#machine-now li:nth-child(2)") |> render() =~ "rose"
  end

  test "wherever CPU and memory are shown, the disk is too",
       %{conn: conn} = ctx do
    agent = agent(ctx, %{"name" => "crunch"})
    report(ctx, agent, %{})

    {:ok, home, _html} = live(conn, ~p"/")
    # Home's card draws it as a bar beside CPU and memory.
    eventually(
      fn ->
        has_element?(
          home,
          ~s|#card-machines [role="meter"][aria-label="Disk"][aria-valuenow="60"]|
        )
      end,
      "the disk on Home"
    )

    # Shares only, pooled across the machines: no sizes on Home.
    refute render(home) =~ "free of"
    # With more than one machine, each is drawn on Home, its disk with it.
    chips =
      render_component(&LoopyardWeb.UI.Home.home_machines/1,
        fleet: %{
          Loopyard.Fleet.snapshot()
          | machines: Loopyard.Machines.list() |> List.duplicate(2) |> List.flatten()
        }
      )

    # A line each: what is used of what there is, and what is left.
    assert chips =~ ~r/data-room="disk".*600 GB of 1 TB.*400 GB free/s
    assert chips =~ ~r/data-room="cpu".* of \d+ cores.*\d+ free/s
    assert chips =~ ~r/data-room="memory".*\d+ of \d+ GB.*\d+ GB free/s

    # The chip shows the disk too, under its memory.
    assert chips =~
             ~r/aria-label="Disk on [^"]+"[^>]*aria-valuenow="60"|aria-valuenow="60"[^>]*aria-label="Disk on/

    {:ok, machines, _html} = live(conn, ~p"/machines")
    assert render(machines) =~ "60% used"
    # Each machine in the list is drawn as its chip: cores, memory and disk.
    assert has_element?(
             machines,
             ~s|#machine-#{ctx.machine.id} [role="img"][aria-label*="cores busy"]|
           )

    assert has_element?(
             machines,
             ~s|#machine-#{ctx.machine.id} [role="meter"][aria-label^="Disk on"]|
           )

    assert Loopyard.Vitals.disk_used(%{disk_total_kb: 1000, disk_free_kb: 200}) == 0.8
    assert Loopyard.Vitals.disk_used(%{disk_total_kb: nil, disk_free_kb: 200}) == nil
    assert Loopyard.Vitals.disk_used(%{}) == nil
  end

  test "a maxed-out machine is called out in red wherever machines are summed up",
       %{conn: conn} = ctx do
    # The rule: maxed is red, getting there amber, else nothing.
    assert %{cpu: :bad, mem: nil, disk: nil} =
             Loopyard.Vitals.strain(%{
               cpus: 10,
               cpu: 120.0,
               load: [310.0],
               mem_total_kb: 100,
               mem_used_kb: 50
             })

    assert %{mem: :bad, disk: :bad} =
             Loopyard.Vitals.strain(%{
               "mem_total_kb" => 100,
               "mem_used_kb" => 95,
               "disk_total_kb" => 2_000_000_000,
               "disk_free_kb" => 120_000_000
             })

    assert %{cpu: :warn, mem: :warn, disk: :warn} =
             Loopyard.Vitals.strain(%{
               cpus: 4,
               cpu: 310.0,
               mem_total_kb: 100,
               mem_used_kb: 85,
               disk_total_kb: 1_000_000_000,
               disk_free_kb: 150_000_000
             })

    assert Loopyard.Vitals.strain(nil) == %{cpu: nil, mem: nil, disk: nil}

    # A machine 94% full and loaded far past its cores.
    Machines.vitals(ctx.machine.id, %{
      "load" => [310.0],
      "cpus" => 10,
      "cpu" => 300.0,
      "mem_total_kb" => 16_777_216,
      "mem_used_kb" => 8_388_608,
      "disk_total_kb" => 2_000_000_000,
      "disk_free_kb" => 120_000_000,
      "procs" => []
    })

    {:ok, machines, _html} = live(conn, ~p"/machines")
    row = ~s|#machine-#{ctx.machine.id}|
    # Its Load and Disk in red, words and bars; its memory, fine, stays calm.
    assert render(element(machines, row)) =~ "text-brand-rose"

    assert render(element(machines, row)) =~ "94% used"

    {:ok, home, _html} = live(conn, ~p"/")
    eventually(fn -> render(home) =~ "Maxed out:" end, "the callout on Home")
    assert render(home) =~ "CPU and disk on"
    assert render(home) =~ "bg-rose-400"
  end

  test "a machine's words" do
    alias LoopyardWeb.UI.Vitals
    assert Vitals.storage(976_562_500) == "1 TB"
    assert Vitals.storage(390_625_000) == "400 GB"
    assert Vitals.machine_share(150.0, 10) == "15%"
    assert Vitals.machine_share(12.0, 10) == "1.2%"
    assert Vitals.machine_share(0.0, 10) == "0%"
    assert Vitals.machine_share(0.2, 10) == "0%"
    assert Vitals.uptime(90_000) == "25 h"
    assert Vitals.uptime(400_000) == "4 days"
  end

  test "beside an agent, rows say what it takes and where", %{conn: conn} = ctx do
    agent = agent(ctx, %{"name" => "crunch"})
    {:ok, view, _html} = live(conn, ~p"/agents/#{agent.id}")
    # The machine's readings are the column's Machine view.
    render_click(element(view, "#view-machine"))
    line = find_live_child(view, "agent-vitals-" <> agent.id)
    assert line
    # Not running: the rows are there, with a dash, so nothing comes and goes.
    assert render(line) =~ "CPU"
    assert render(line) =~ "—"

    report(ctx, agent, %{})

    eventually(
      fn ->
        html = render(line)

        html =~ "12%" and html =~ "480 MB" and
          html =~ ~s|href="/agents/#{agent.id}/process"|
      end,
      "the agent's rows"
    )

    # Where: the column's head names the machine, above the rows.
    assert has_element?(view, "#machine-head", ctx.machine.name)

    # The machine's disk is beside them, as a share: a full one stops every
    # agent on it.
    assert render(line) =~ "Disk"
    assert render(line) =~ "60% used"

    # And how the machine is connected: its own group, its way said in
    # full, then its round trip and the data each way. The machine Loopyard
    # runs on is connected over nothing, and has none.
    if Machines.get(ctx.machine.id).local do
      refute has_element?(line, "#agent-connection")
    else
      connection = line |> element("#agent-connection") |> render()
      assert connection =~ "Connection"
      assert connection =~ ~r/Direct|Through the relay/
      assert connection =~ "Round trip"
      assert connection =~ "Received"
      assert connection =~ "Sent"
    end

    refute render(view) =~ "Where crunch runs"

    # Its process ends: the rows stay, their figures a dash.
    report(ctx, agent, %{"exited" => true})
    eventually(fn -> render(line) =~ "—" end, "the figures going to a dash")
    assert render(line) =~ "CPU"
  end

  test "the line's words" do
    alias LoopyardWeb.UI.Vitals
    now = %{now: true, cpu: 12.4, rss_kb: 491_520}
    assert Vitals.agent_line(now, "studio") == "CPU 12% · RAM 480 MB on studio"
    assert Vitals.agent_line(%{now | cpu: nil}, "studio") == "RAM 480 MB on studio"
    assert Vitals.agent_line(%{now | now: false}, "studio") == nil
    assert Vitals.agent_line(nil, "studio") == nil
    # Dollars carry their thousands.
    assert LoopyardWeb.UI.Words.money(2218.4) == "$2,218"
    assert LoopyardWeb.UI.Words.money(1_204_000) == "$1,204,000"
    assert LoopyardWeb.UI.Words.money(84.66) == "$84.66"
  end
end
