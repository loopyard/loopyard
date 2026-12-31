defmodule LoopyardWeb.PagesTest do
  # The pages, driven the way a browser drives them, over a real agent with the
  # stand-in Claude behind it.
  use Loopyard.Case, async: false

  use LoopyardWeb, :verified_routes

  import Plug.Conn, only: [get_resp_header: 2, put_req_header: 3]
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @endpoint LoopyardWeb.Endpoint

  setup do
    {:ok, conn: Loopyard.TestSession.conn(build_conn())}
  end

  defp open_agent(conn, ctx, attrs \\ %{}) do
    agent = agent(ctx, attrs)
    {:ok, view, html} = live(conn, ~p"/agents/#{agent.id}")
    {agent, view, html}
  end

  defp say(view, text), do: view |> form("#composer", %{text: text}) |> render_submit()

  defp shows(view, what),
    do: eventually(fn -> render(view) =~ what end, "the page showing #{inspect(what)}")

  test "shared settings and record links open the detail screen in the native shell", %{
    conn: conn
  } do
    {:ok, settings, _} = live(conn, "/settings")

    assert has_element?(
             settings,
             ~s(#settings-add-device[href="/devices/new"][data-shell="push"]),
             "Add a device"
           )

    assert has_element?(
             settings,
             ~s(#settings-remote[href="/remote"][data-shell="push"]),
             "Remote access"
           )

    {:ok, people, _} = live(conn, "/people")
    assert has_element?(people, ~s(.listing a[href="/people/me"][data-shell="push"]))
    assert has_element?(people, ~s(nav[aria-label="Home"] a[aria-current="page"]), "People")
  end

  test "nobody gets a page without being signed in, and a session is kept for a year" do
    assert redirected_to(get(build_conn(), "/inference")) == "/welcome"
    assert post(build_conn(), "/hello", %{"name" => "Ana"}).status in [401, 403]

    # Remembered for a year, and the year starts over with each page: a phone
    # that ends the browser's session does not make it sign in again.
    conn = Loopyard.TestSession.conn(build_conn()) |> get("/inference")
    assert html_response(conn, 200)

    assert %{max_age: 31_536_000} =
             conn.resp_cookies[LoopyardWeb.Session.name(:http)]

    conn = get(recycle(conn), "/inference")
    assert html_response(conn, 200)

    assert %{max_age: 31_536_000} =
             conn.resp_cookies[LoopyardWeb.Session.name(:http)]
  end

  test "a name is changed over the page it was opened from, and the pages open under it load again",
       %{conn: conn} do
    {:ok, view, _html} = live(conn, "/inference")

    page = conn |> put_req_header("referer", "http://www.example.com/inference") |> get("/hello")
    html = html_response(page, 200)
    assert html =~ ~s(data-shell-present="sheet")
    assert html =~ ~s(name="from" value="/inference")
    refute html =~ "Saved."

    saved = post(recycle(page), "/hello", %{"name" => "Patricia", "from" => "/inference"})
    assert redirected_to(saved) == "/hello?saved=1&from=%2Finference"
    # The name is the person's, so it changes on every device of theirs.
    assert Enum.any?(Loopyard.People.list(), &(&1.name == "Patricia"))

    on_exit(fn ->
      with %{id: id} <- Enum.find(Loopyard.People.list(), &(&1.name == "Patricia")),
           do: Loopyard.People.rename(id, "Pat")
    end)

    assert_redirect(view, "/inference")

    html = html_response(get(recycle(saved), "/hello?saved=1&from=%2Finference"), 200)
    assert html =~ "Saved."
    refute html_response(get(recycle(saved), "/hello"), 200) =~ "Saved."
    assert html =~ ~s(href="/inference" data-shell="dismiss")
    assert html =~ ~s(data-shell-present="sheet")

    # A way back is only ever a path here.
    html = html_response(get(recycle(saved), "/hello?from=//elsewhere.example"), 200)
    refute html =~ "elsewhere.example"
  end

  test "the left column says who is here and which agent they have open, and a message says who typed it",
       %{conn: conn} = ctx do
    agent = agent(ctx, %{"name" => "billing"})
    {:ok, view, _html} = live(conn, "/agents/#{agent.id}")
    ana = Loopyard.TestSession.conn(build_conn(), "Ana", "member")
    {:ok, other, _html} = live(ana, "/")
    eventually(fn -> other |> element("#people-here") |> render() =~ "billing" end)
    assert other |> element("#people-here") |> render() =~ "Pat"
    # Who is named there and what they have open are each a link to its page.
    assert has_element?(other, ~s|#people-here a[href^="/people/"]|, "Pat")
    assert has_element?(other, ~s|#people-here a[href="/agents/#{agent.id}"]|, "billing")
    {:ok, _overview, html} = live(ana, "/")
    assert html =~ "people-here"

    view |> form("#composer", %{"text" => "hello there"}) |> render_submit()
    shows(view, "hello there")
    assert render(view) =~ "Pat"

    # The message opens on a page of its own, which gives its plain text for
    # copying and leads back to where it was said, marked for a moment.
    # (Until Claude has it, it waits over the message box and has no page yet.)
    link = ~r{href="(/agents/#{agent.id}/items/[\w-]+)"}
    eventually(fn -> render(view) =~ link end, "the message in the conversation")
    [_, path] = Regex.run(link, render(view))
    {:ok, _own, html} = live(conn, path)
    assert html =~ "hello there" and html =~ "View in chat" and html =~ path <> "/raw"
    assert conn |> get(path <> "/raw") |> response(200) == "hello there"
    assert conn |> get("/agents/#{agent.id}/items/nothing-here/raw") |> response(404)
    key = path |> String.split("/") |> List.last()
    {:ok, _at, html} = live(conn, "/agents/#{agent.id}?at=#{key}")
    assert html =~ "at-flash"
  end

  test "the preview keeps short messages intact and bounds very long single lines" do
    preview = fn text ->
      render_component(&LoopyardWeb.Chat.turn_content/1,
        item: %{
          id: "u:1",
          text: text,
          images: [%{sha: "shot", width: 390, height: 844}],
          files: [%{name: "report.pdf", sha: "document"}]
        },
        base: "/agents/demo",
        at: "/agents/demo/items/u-1"
      )
    end

    refute preview.("a\nb\nc\nd\ne\nf") =~ "data-turn-excerpt"
    assert preview.("a\nb\nc\nd\ne\nf\ng") =~ "Show all 7 lines"
    line = String.duplicate("🍎", 480)
    refute preview.(line) =~ "data-turn-excerpt"
    html = preview.(line <> "oversize")
    assert html =~ line
    assert html =~ "Show full message"
    refute html =~ "oversize"

    # A collapsed paste never hides the files travelling with it.
    fragment = LazyHTML.from_fragment(html)

    assert [_] =
             LazyHTML.query(fragment, "[data-turn-excerpt] ~ [data-pictures] img")
             |> Enum.to_list()

    assert [_] =
             LazyHTML.query(fragment, ~s|[data-turn-excerpt] ~ p a[href$="/document"]|)
             |> Enum.to_list()
  end

  test "the conversation and composer share the reading column", %{conn: conn} = ctx do
    {_, view, _} = open_agent(conn, ctx)
    assert has_element?(view, "#conversation > .chat-column")
    assert has_element?(view, "#composer > .chat-column [data-dropbox] #composer-box textarea")
    assert has_element?(view, "#composer.pb-safe [data-dropbox] [data-box-tools].px-minor")
    refute has_element?(view, "#composer [data-box-tools].-ml-mid")
    assert has_element?(view, ~s|#composer [data-dropbox][class*="rounded"]|)
    assert has_element?(view, ~s|#composer [data-dropbox][class*="ring-"]|)
  end

  test "an agent's process has a page of its own, where it is stopped or the agent archived",
       %{conn: conn} = ctx do
    agent = agent(ctx, %{"name" => "billing"})
    {:ok, view, html} = live(conn, "/agents/#{agent.id}")
    refute html =~ "Stop the process"
    assert has_element?(view, ~s|header a[data-shell-title][href="/agents/#{agent.id}/details"]|)
    {:ok, settings, _} = live(conn, "/agents/#{agent.id}/details?view=machine")
    assert has_element?(settings, "#agent-restart[disabled]")
    # The machine it runs on, named under its name, is a link to the machine.
    assert has_element?(settings, ~s|a[href="/machines/#{ctx.machine.id}"][data-shell="push"]|)
    refute has_element?(settings, "#conversation[phx-hook=Scroll]")
    assert has_element?(view, "#conversation[phx-hook=Scroll]")
    assert has_element?(settings, ~s|#agent-process a[href="/agents/#{agent.id}/process"]|)

    {:ok, process, html} = live(conn, "/agents/#{agent.id}/process")
    assert html =~ "Stop the process"
    assert has_element?(process, ~s|button[phx-click="stop"][disabled]|)
    refute html =~ "Your next message starts a new process"
    assert html =~ agent.folder

    # A folder kept as `~/...` is shown in full, as its machine has it.
    home = Loopyard.Machines.get(ctx.machine.id).home
    assert is_binary(home)
    tilde = %{agent | folder: "~/somewhere"}
    assert Agents.full_folder(tilde) == Path.join(home, "somewhere")
    assert Agents.full_folder(%{agent | folder: "~"}) == home
    assert has_element?(process, "#process-facts")

    :ok = Agents.send_message(agent.id, "hello")
    shows(process, "Your next message starts a new process")
    refute has_element?(process, ~s|button[phx-click="stop"][disabled]|)

    process |> element("button", "Archive agent") |> render_click()
    assert_push_event(process, "shell-close", %{to: "/"})
    assert Agents.list() |> Enum.all?(&(&1.id != agent.id))
  end

  test "kept on a home screen it is an app: a manifest, its icons and the page's own links to them",
       %{conn: conn} do
    manifest = conn |> get("/manifest.webmanifest") |> response(200) |> Jason.decode!()
    assert manifest["display"] == "standalone"
    assert manifest["name"] == "Loopyard"

    for %{"src" => src} <- manifest["icons"] do
      assert conn |> get(src) |> response(200)
    end

    page = conn |> get("/") |> html_response(200)
    assert page =~ ~s|rel="manifest"|
    assert page =~ ~s|rel="apple-touch-icon"|
    assert page =~ "viewport-fit=cover"
  end

  test "a page with nothing in it yet says what it is for and leads on", %{conn: conn} do
    # An account and no agent: home and the fleet say what an agent is, and
    # each has the way to make one.
    {:ok, home, _html} = live(conn, "/")
    assert has_element?(home, "#home-empty h2", "No agents yet")
    assert has_element?(home, ~s|#home-empty a[href="/agents/new"][data-shell="sheet"]|)

    {:ok, fleet, _html} = live(conn, "/activity")
    assert has_element?(fleet, ~s|#fleet-empty a[href="/agents/new"]|)
    refute has_element?(fleet, "#agents-day")
    refute has_element?(home, "#home-agents")
  end

  test "every page renders", %{conn: conn} = ctx do
    agent(ctx, %{"name" => "billing", "group" => "shop"})

    for {path, expected} <- [
          {"/", "billing"},
          {"/agents/new", "Create agent"},
          {"/activity", "billing"},
          {"/inference", ctx.a.name},
          {"/machines", ctx.machine.name},
          {"/ports", "Ports"}
        ] do
      {:ok, _view, html} = live(conn, path)
      assert html =~ expected
    end
  end

  test "Home's This device card is the device in hand, how it is connected now, and opens it" do
    {_person, device, secret} = Loopyard.TestSession.device()

    # On the network, not this computer: direct, in the words its page uses.
    conn =
      %{build_conn() | remote_ip: {10, 0, 1, 5}}
      |> Plug.Test.init_test_session(%{"device" => secret})

    {:ok, home, _html} = live(conn, "/")
    card = ~s|a#card-device[href="/devices/#{device.id}"]|
    assert has_element?(home, card, "This device")
    assert has_element?(home, card, "Direct, on your network")
    assert has_element?(home, card, "Mac")

    {:ok, page, _html} = live(conn, "/devices/#{device.id}")
    assert has_element?(page, "#device-connection-now", "Direct, on your network")
  end

  test "home sums up each thing Loopyard has, and each summary opens the whole of it",
       %{conn: conn} = ctx do
    agent = agent(ctx, %{"name" => "billing"})
    {:ok, home, _html} = live(conn, "/")

    # A large card for each part of the fleet, the whole card the way in.
    for {card, to} <- [
          {"card-activity", "/activity"},
          {"card-inference", "/inference"},
          {"card-machines", "/machines"}
        ] do
      assert has_element?(home, ~s|a##{card}[href="#{to}"]|)
    end

    # Inference is one figure across the accounts, what is used, and comes
    # first: the same figure as the badge atop the column.
    assert has_element?(home, "#card-inference", "used")

    assert home
           |> render()
           |> then(&(:binary.match(&1, "card-inference") < :binary.match(&1, "card-activity")))

    assert has_element?(home, ~s|#home-agents h2 a[href="/activity"]|)

    for path <- ~w(devices people ports remote) do
      assert has_element?(home, ~s|a#home-#{path}[href="/#{path}"][data-shell="push"]|)
    end

    # New agent is in the rail or phone bar. No extra copies in the page.
    refute has_element?(home, ~s|main a[href="/agents/new"]|)
    assert has_element?(home, ~s|header a[href="/agents/new"][data-shell-item="add"]|)
    assert has_element?(home, "#card-inference", "tokens")

    # This device: how the one in hand reaches it now, opening its page.
    assert has_element?(home, ~s|a#card-device[href^="/devices/"]|, "This device")
    refute has_element?(home, "#card-reach")
    refute has_element?(home, "#home-people", "Invite someone")

    # The agents are the last day's work, not a list of them: none yet.
    assert has_element?(home, "#home-agents", "Quiet for the last 24 hours")
    refute has_element?(home, ~s|#home-agents a[href="/agents/#{agent.id}"]|)

    assert has_element?(home, ~s|#home-grow a[href="/machines/new"]|, "Add a machine")
    assert has_element?(home, ~s|#home-grow a[href="/devices/new"]|, "Add a device")
    refute has_element?(home, "#home-devices-add")
    refute has_element?(home, "#home-phone")
    refute render(home) =~ "More inference to burn"
  end

  test "Home only suggests actions a member can take" do
    member = Loopyard.TestSession.conn(build_conn(), "Ana", "member")
    {:ok, home, _} = live(member, "/")
    assert has_element?(home, ~s|a#home-people[href="/people"]|)
    refute has_element?(home, "#home-people", "Invite someone")
    refute has_element?(home, ~s|#home-summaries a[href="/machines/new"]|)
    assert has_element?(home, ~s|#home-grow a[href="/devices/new"]|)
    assert has_element?(home, ~s|#home-grow a[href="/accounts/new"]|)
  end

  test "a member adds accounts and names them; signing one in again and removing it are an owner's",
       ctx do
    member = Loopyard.TestSession.conn(build_conn(), "Ana", "member")
    assert {:ok, _, _} = live(member, "/accounts/new")

    {:ok, codex} = Loopyard.Accounts.add_codex("Codex", "sk-abcdefghijklmnopqrstuvwxyz")
    on_exit(fn -> Loopyard.Accounts.remove(codex.id) end)

    assert {:error, {:redirect, %{to: "/inference"}}} =
             live(member, "/accounts/#{codex.id}/codex")

    {:ok, page, html} = live(member, "/accounts/#{codex.id}/settings")
    refute html =~ "Remove account"
    refute html =~ "Sign in again"
    for _ <- 1..2, do: render_hook(page, "remove", %{})
    assert Loopyard.Accounts.get(codex.id)

    {:ok, list, _} = live(member, "/inference")
    render_hook(list, "remove", %{"id" => codex.id})
    assert Loopyard.Accounts.get(codex.id)

    Loopyard.Accounts.refuse(ctx.a.id, "No longer accepted.")
    on_exit(fn -> Loopyard.Accounts.works(ctx.a.id) end)
    {:ok, _, html} = live(member, "/accounts/#{ctx.a.id}")
    assert html =~ "An owner can sign it in again."
    refute html =~ ~s(phx-click="sign_in")
  end

  test "Inference leads with seven-day usage and estimated cost, then account details",
       %{conn: conn} = ctx do
    agent = agent(ctx, %{"name" => "billing"})
    {:ok, accounts, _html} = live(conn, "/inference")

    assert page_title(accounts) =~ "Inference"
    assert has_element?(accounts, "#accounts-week-title", "Last 7 days")
    assert has_element?(accounts, "#accounts-week h3", "Tokens")
    assert has_element?(accounts, "#accounts-week h3", "Est. API cost")
    assert has_element?(accounts, "#accounts-week", "No estimate")
    refute has_element?(accounts, "#accounts-week", "% used")

    assert has_element?(
             accounts,
             "#accounts-week + #account-rows [data-provider] h3",
             "Anthropic"
           )

    assert has_element?(accounts, "details#inference-estimates summary", "How estimates work")

    row = "details#account-#{agent.account_id}"
    assert has_element?(accounts, row <> " summary", "agent")
    refute has_element?(accounts, ~s|#{row} [role="meter"]|)

    Accounts.observe(agent.account_id, %{
      "unifiedWindows" => %{
        "seven_day" => %{"utilization" => 0.26},
        "five_hour" => %{"utilization" => 0.91}
      }
    })

    eventually(fn -> has_element?(accounts, ~s|#{row} [role="meter"]|) end, "limits to arrive")
    assert has_element?(accounts, row <> " summary", "Week 26%")
    assert has_element?(accounts, row <> " summary", "5 hours 91%")
    refute has_element?(accounts, "#accounts-week", "26%")

    assert has_element?(
             accounts,
             ~s|#{row} a[href="/accounts/#{agent.account_id}"][data-shell="push"]|
           )

    assert has_element?(accounts, ~s|#{row} [role="meter"]|)
    assert has_element?(accounts, row <> " table", "24 h")
    refute has_element?(accounts, ~s|#{row} a[href="/agents/#{agent.id}"]|)
  end

  test "usage stays in the weekly chart when the original account is gone", ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")
    eventually(fn -> phase(agent.id) == :ready end)
    :ok = Agents.move(agent.id, ctx.b.id)
    eventually(fn -> Agents.get(agent.id).account_id == ctx.b.id end)
    :ok = Accounts.remove(ctx.a.id)
    {:ok, page, _} = live(ctx.conn, "/inference")
    assert has_element?(page, ~s|#accounts-week [title="Other usage"]|)
    assert has_element?(page, "#account-rows", "Other usage")
    refute has_element?(page, "#account-#{ctx.a.id}")
    assert %{other_usage: %{spent: %{tokens_week: 105}}} = Loopyard.Fleet.snapshot()
  end

  test "a machine whose disk is filling says so on Home's card and atop the column",
       %{conn: conn} = ctx do
    gb = 1_048_576

    Loopyard.Vitals.record(ctx.machine.id, %{
      "cpus" => 10,
      "cpu" => 100.0,
      "mem_total_kb" => 64 * gb,
      "mem_used_kb" => 32 * gb,
      "disk_total_kb" => 1800 * gb,
      "disk_free_kb" => 12 * gb,
      "procs" => []
    })

    :sys.get_state(Loopyard.Vitals)
    {:ok, home, _html} = live(conn, "/")

    assert has_element?(home, "#card-machines", "Disk almost full")
    assert has_element?(home, "#card-machines", "free on #{ctx.machine.name}")
    # How much there is of each, beside its name.
    assert has_element?(home, "#card-machines", "10 cores")
    assert has_element?(home, "#card-machines", "64 GB")
    assert has_element?(home, "#rail-disk", "Disk almost full on #{ctx.machine.name}")
  end

  test "Home pools the machines: each resource one share of them all, each machine a segment" do
    gb = 1_048_576
    m = fn id -> %{machine: %{id: id}, attached: true} end

    for {id, cpu, mem, disk_free} <- [{"pool-a", 400.0, 8, 100}, {"pool-b", 0.0, 24, 300}] do
      Loopyard.Vitals.record(id, %{
        "cpus" => 8,
        "cpu" => cpu,
        "mem_total_kb" => 32 * gb,
        "mem_used_kb" => mem * gb,
        "disk_total_kb" => 500 * gb,
        "disk_free_kb" => disk_free * gb,
        "procs" => []
      })
    end

    :sys.get_state(Loopyard.Vitals)
    pool = LoopyardWeb.UI.Home.pool([m.("pool-a"), m.("pool-b")])

    assert pool.on == 2
    assert pool.cpu.share == 0.25
    assert Enum.map(pool.cpu.parts, & &1.share) == [0.25, 0.0]
    assert pool.mem.share == 0.5
    assert Enum.map(pool.mem.parts, & &1.share) == [0.125, 0.375]
    assert pool.disk.share == 0.6
    assert Enum.map(pool.disk.parts, & &1.i) == [0, 1]
  after
    Loopyard.Vitals.forget("pool-a")
    Loopyard.Vitals.forget("pool-b")
  end

  test "a page inside a place goes up to it: the phone's ‹ names it, a wide window keeps its tabs",
       %{conn: conn} = ctx do
    {:ok, machine, _html} = live(conn, "/machines/#{ctx.machine.id}")

    assert has_element?(machine, ~s|header a[href="/machines"]|, "Machines")
    refute has_element?(machine, ~s|header a[href="/home"]|, "Home")

    assert has_element?(
             machine,
             ~s|nav[aria-label="Home"] a[href="/machines"][aria-current="page"]|
           )

    # A place itself goes up to Home, as before.
    {:ok, machines, _html} = live(conn, "/machines")
    assert has_element?(machines, ~s|header a[href="/home"]|, "Home")
  end

  test "a disk is judged by what is free: little on a large disk is low, much on a small one is not" do
    gb = 1_048_576
    disk = &LoopyardWeb.UI.Home.disk(%{disk_total_kb: &1 * gb, disk_free_kb: &2 * gb})

    assert disk.(1800, 12).tone == :bad
    assert disk.(1800, 40).tone == :warn
    assert disk.(1800, 200).tone == nil
    assert disk.(256, 60).tone == nil
    assert LoopyardWeb.UI.Home.disk(%{}) == nil
  end

  test "the native app is told its bar and the agents to its left by the page, and a browser shows none of it",
       %{conn: conn} = ctx do
    agent = agent(ctx, %{"name" => "billing"})
    other = agent(ctx, %{"name" => "website"})

    # One section, the agents: its page is the screen to the left of
    # whatever is open on a phone. One tab alone draws no bar.
    tab =
      ~s|nav[data-shell-tabs][hidden] a[href="/agents"][data-shell-tab="agents"][data-shell-root="/"][aria-current="page"]|

    {:ok, home, _html} = live(conn, "/")
    assert has_element?(home, tab)
    assert home |> render() |> String.split("data-shell-tab=") |> length() == 2
    {:ok, fleet, _html} = live(conn, "/activity")
    assert has_element?(fleet, tab)
    {:ok, chat, _html} = live(conn, "/agents/#{agent.id}")
    assert has_element?(chat, tab)

    # Home's bar is the app's: its title, a plus that makes an agent (in a
    # wide window's toolbar too), and no copy of it in the page there.
    assert has_element?(
             home,
             ~s|header[data-shell-chrome="header"][data-shell-title="#{Loopyard.name()}"]|
           )

    assert has_element?(
             home,
             ~s|header a[href="/agents/new"][data-shell="sheet"][data-shell-item="add"][data-shell-icon="plus"]|
           )

    refute has_element?(home, ~s|a.in-toolbar[href="/agents/new"]|)
    assert has_element?(home, ~s|header a[href="/settings"]|)

    # The settings: a phone's way to the places, each pushed.
    {:ok, settings, _html} = live(conn, "/settings")

    for place <- ~w(/activity /inference /machines /ports) do
      assert has_element?(settings, ~s|main a[href="#{place}"][data-shell="push"]|)
    end

    assert has_element?(settings, ~s|main a[href="/activity"]|, "All quiet")

    # A page of places is titled as the page is, with the column of agents
    # beside it as beside an agent: without it Home was a dead end.
    assert has_element?(fleet, ~s|header[data-shell-title="Agents"]|)
    assert has_element?(fleet, "aside[data-shell-sidebar]")
    # Home's places are tabs across the page, the one in force marked.
    assert has_element?(
             fleet,
             ~s|nav[aria-label="Home"] a[href="/activity"][aria-current="page"]|
           )

    assert has_element?(fleet, ~s|nav[aria-label="Home"] a[href="/inference"]|, "Inference")

    # Every page's title says what its heading says, and the tab that opens it.
    assert page_title(fleet) =~ "Agents"
    assert has_element?(settings, ~s|main a[href="/activity"]|, "Agents")
    assert has_element?(settings, ~s|main a[href="/inference"]|, "Inference")
    {:ok, adding, _html} = live(conn, "/machines/new")
    assert page_title(adding) == "Add a machine"
    {:ok, machine, _html} = live(conn, "/machines/#{ctx.machine.id}")
    assert page_title(machine) =~ ctx.machine.name

    # An agent's bar: its name and facts as the marked words, the way back
    # and the settings as the app's own buttons.
    {:ok, view, _html} = live(conn, "/agents/#{agent.id}")
    bar = ~s|[data-shell-chrome="header"]|
    refute has_element?(view, bar <> "[data-shell-title]")
    assert has_element?(view, bar <> " [data-shell-title]", "billing")
    # (In a browser the way back is to `/`, where it starts on the agents;
    # the app's goes to its switcher, `BrowserStartTest`.)
    assert has_element?(view, bar <> ~s| a[data-shell-item="back"][href="/"]|)

    # No plus on an agent: a new agent is made from the agents, one swipe left.
    refute has_element?(view, bar <> ~s| a[data-shell-item="add"]|)

    assert has_element?(
             view,
             bar <> ~s| a#machine-open[href="/agents/#{agent.id}/details?view=machine"]|
           )

    refute has_element?(view, "#panel[popover]")
    assert has_element?(view, "#conversation")
    # Not in the bar, which the app does not draw: its own button opens it.
    refute has_element?(view, "[data-shell-chrome] #panel")

    # The title opens settings and leaves agent switching in the rail.
    refute has_element?(view, "[data-shell-menu]")
    refute has_element?(view, "[data-shell-warm]")
    refute has_element?(view, bar <> " a [data-shell-title]")

    {:ok, switcher, _html} = live(conn, "/agents")
    refute has_element?(switcher, "[data-shell-present]")
    rail = find_live_child(switcher, "rail")
    assert has_element?(rail, ~s|a[data-agent-state] rect[rx="6"][fill-opacity="0.15"]|)
    # A new agent opens as a sheet.
    assert has_element?(rail, ~s|a#new-agent[href="/agents/new"][data-shell="sheet"]|)
    assert has_element?(rail, ~s|#new-agent[class~="dark:bg-neutral-800"]|)
    refute has_element?(rail, "#sound")
    refute has_element?(rail, ~s|a[href="/inference"]|)
    # At its top, you and how many agents work; pressed, the overview.
    assert has_element?(rail, ~s|a#rail-home[href="/"]|)

    # Each agent takes the main screen's place when chosen from the left.
    # Nothing in its address says which agent it was opened over.
    for a <- [agent, other] do
      assert has_element?(rail, ~s|a[href="/agents/#{a.id}"][data-shell="push"]|, a.name)
    end

    refute has_element?(rail, "[aria-current]")

    # Someone following a watch link is not the owner: no switcher, no column.
    {:ok, token} = Loopyard.Agents.watch_link(agent.id)
    {:ok, watch, _html} = live(conn, "/watch/" <> token)
    refute has_element?(watch, "[data-shell-warm]")
    refute has_element?(watch, "[data-shell-sidebar]")
  end

  test "a new agent opens as a sheet in the app; adding an account goes further in",
       %{conn: conn} = ctx do
    {:ok, home, _html} = live(conn, "/")
    assert has_element?(home, ~s|a[href="/agents/new"][data-shell="sheet"]|)
    {:ok, accounts, _html} = live(conn, "/accounts")
    assert has_element?(accounts, ~s|a[href="/accounts/new"][data-shell="push"]|)

    {:ok, new_agent, _html} = live(conn, "/agents/new")
    assert has_element?(new_agent, ~s|[data-shell-present="sheet"]|)
    assert has_element?(new_agent, ~s|a[href="/"][data-shell="dismiss"]|, "Cancel")
    {:ok, new_account, _html} = live(conn, "/accounts/new")
    refute has_element?(new_account, "[data-shell-present]")

    # The pages a flow lands on do not say sheet, which is how the app knows
    # the flow is over.
    refute has_element?(home, "[data-shell-present]")
    refute has_element?(accounts, "[data-shell-present]")
    # A new agent's page, where its flow lands, takes the screen's place.
    {:ok, landing, _html} = live(conn, "/agents/" <> agent(ctx, %{"name" => "new"}).id)
    refute has_element?(landing, "[data-shell-present]")
  end

  test "an agent's back arrow leads to the agents, where another is one press away",
       %{conn: conn} = ctx do
    one = agent(ctx, %{"name" => "billing"})
    other = agent(ctx, %{"name" => "shop"})
    {:ok, view, _html} = live(conn, "/agents/#{one.id}")
    assert has_element?(view, ~s|header a[href="/"][aria-label="Agents"]|)
    refute has_element?(view, "a#switch")

    # The agents alone, as they are beside an agent; the places are home's.
    {:ok, column, _html} = live(conn, "/agents")
    assert has_element?(column, ~s|nav[aria-label=Agents] a[href="/agents/#{other.id}"]|)
    assert has_element?(column, ~s|nav[aria-label=Agents] a[href="/agents/#{one.id}"]|)

    # In the app on a phone this column is a screen of its own: the way
    # home opens in the main screen, as an agent's row does, not in it.
    assert has_element?(
             find_live_child(column, "rail"),
             ~s|a#rail-home[href="/"][data-shell="push"]|
           )

    refute has_element?(column, ~s|nav[aria-label=Agents] a[href="/inference"]|)

    # Beside an agent the column is what it is everywhere: the agents, and
    # this Loopyard up top, with its week, the way to the overview.
    beside = find_live_child(view, "rail")
    assert has_element?(beside, ~s|a[href="/agents/#{other.id}"]|)
    refute has_element?(beside, ~s|a[href="/inference"]|)
    assert has_element?(beside, ~s|a#rail-home[href="/"]|)
    refute has_element?(beside, ~s|a#rail-home[aria-current]|)
    assert has_element?(beside, ~s|a#rail-home[data-shell="inline"]|)
    assert has_element?(beside, ~s|a#rail-new-agent[href="/agents/new"][data-shell="sheet"]|)

    # Listed by who needs a person first, unless the reader would rather have
    # the groups; the choice is kept for them.
    rail = find_live_child(column, "rail")

    assert render(rail) =~ "Idle" and
             has_element?(rail, "#rail-sort", "Status")

    # A row says whose it is, for files dropped on it (app.js takes them there).
    assert has_element?(rail, ~s|a[href="/agents/#{other.id}"][data-drop-agent="#{other.id}"]|)

    refute has_element?(rail, ~s|a[title^="New agent"]:not(#new-agent):not(#rail-new-agent)|)
    rail |> element(~s|button[phx-click="group_by"][phx-value-by="group"]|) |> render_click()
    assert has_element?(rail, ~s|#rail-group-group[aria-pressed="true"]|)
    # Grouped, the rows are still sorted as chosen: each says its own.
    assert has_element?(rail, "#rail-sort", "Status")
    assert has_element?(rail, ~s|a[title^="New agent"]:not(#new-agent):not(#rail-new-agent)|)
    {:ok, again, _html} = live(conn, "/agents")

    assert has_element?(
             find_live_child(again, "rail"),
             ~s|#rail-group-group[aria-pressed="true"]|
           )
  end

  test "an agent's group is a menu before its name: one there already, a new one, or none",
       %{conn: conn} = ctx do
    agent(ctx, %{"name" => "billing", "group" => "shop"})
    agent = agent(ctx, %{"name" => "loose"})
    {:ok, view, _} = live(conn, "/agents/#{agent.id}/details?view=machine")
    assert has_element?(view, "#agent-group", "No group")
    refute has_element?(view, "#group-new-form")
    assert has_element?(view, "#side-group-pop button", "shop")

    view |> element("#side-group-pop button", "shop") |> render_click()
    assert Agents.get(agent.id).group == "shop"

    # "New group…" puts a box in the row's place; nothing is filed yet.
    view |> element("#side-group-pop button", "New group…") |> render_click()
    assert Agents.get(agent.id).group == "shop"
    refute has_element?(view, "#agent-group")

    view |> form("#group-new-form") |> render_submit(%{"group" => "ops"})
    assert Agents.get(agent.id).group == "ops"
    assert Agents.get(agent.id).name == "loose"
    assert has_element?(view, "#agent-group", "ops")
  end

  test "the ports page says how ports get there, then lists one that opens it; so does its agent's page",
       %{conn: conn} = ctx do
    {:ok, view, html} = live(conn, "/ports")
    assert html =~ "No ports open yet" and html =~ "start a dev server"
    refute has_element?(view, "#ports-empty", ":4240")
    refute has_element?(view, "#ports-empty", "npm run dev")
    assert has_element?(view, ~s|#ports-empty a[href="/agents/new"]|)
    assert has_element?(view, ~s|a[href="/ports"]|)

    # The runner's side of ports, in this VM like the case's link.
    dir = Path.join(System.tmp_dir!(), "lypages-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf(dir) end)

    start_supervised!(
      {LoopyardRunner.Ports, path: Path.join(dir, "ports.sock"), owns?: fn _, _ -> true end}
    )

    agent = agent(ctx, %{"name" => "shop"})
    eventually(fn -> not has_element?(view, ~s|#ports-empty a[href="/agents/new"]|) end)
    :ok = Agents.send_message(agent.id, "hello")
    eventually(fn -> phase(agent.id) == :ready end, "the agent being ready")
    proc = Agents.proc_id(Agents.get(agent.id))
    {:ok, listener} = :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false])
    {:ok, port} = :inet.port(listener)

    assert {:ok, _} = LoopyardRunner.Ports.open(proc, port, "Rails app")
    shows(view, "Rails app")
    [%{listen: listen}] = Loopyard.Ports.list()
    html = render(view)
    refute html =~ "An agent registers a dev server it starts"
    # Its address opens it; its name leads to its own page, as in every list.
    assert has_element?(
             view,
             ~s|#port-#{listen}-open[target="_blank"][href^="https://www.example.com:#{listen}/.loopyard/open?ticket="]|,
             "www.example.com:#{listen}"
           )

    assert has_element?(view, ~s|#port-#{listen} a[href="/ports/#{listen}"]|, "Rails app")
    # What can be done with it is in plain sight, never behind a menu.
    refute has_element?(view, ~s|#port-#{listen} [popovertarget]|)

    # How busy it is, from requests people made and nothing else.
    assert has_element?(view, "#port-#{listen}", "Quiet")
    Loopyard.Ports.visited(listen)
    eventually(fn -> has_element?(view, "#port-#{listen}", "1 request") end, "the request shown")
    Loopyard.Ports.visited(listen)
    eventually(fn -> has_element?(view, "#port-#{listen}", "2 requests") end, "the next one")

    assert has_element?(view, ~s|#port-#{listen} a[href="/agents/#{agent.id}"]|, "shop")
    assert has_element?(view, ~s|#port-#{listen} a[href="/machines/#{ctx.machine.id}"]|)
    assert html =~ "beam.smp"
    # A port that can be reached is quiet: no colour, no "Offline".
    refute html =~ "Unreachable" or html =~ "Offline"
    # It shows where it opens, at the host the page was reached at, but
    # that address is no link: alone it opens nothing.
    assert has_element?(view, ~s|#port-#{listen}|, "www.example.com:#{listen}")
    refute has_element?(view, ~s|#port-#{listen} a[href="https://www.example.com:#{listen}/"]|)

    # And opens in a browser of the person's own: a link the app hands to
    # the system's browser, with a ticket in it, and a link to copy for any
    # other browser, with a ticket of its own (the plain address opens for
    # nobody: pasted, it was a blank page). That browser will warn about
    # the certificate here.
    [_, open] =
      Regex.run(
        ~r/href="([^"]+)"/,
        view
        |> element(~s|#port-#{listen}-browser[data-shell="external"]|, "Open in browser")
        |> render()
      )

    assert open =~ "https://www.example.com:#{listen}/.loopyard/open?ticket="

    [_, copy] =
      Regex.run(
        ~r/data-text="([^"]+)"/,
        view |> element(~s|#port-#{listen}-copy|) |> render()
      )

    assert copy =~ "https://www.example.com:#{listen}/.loopyard/open?ticket="
    assert copy != open, "each is good once: the copy has a ticket of its own"
    assert html =~ "A copied link opens it once"

    assert html =~ "Your browser will warn about this address"

    # Its own page: what it is, a way to open it on the host the page was
    # reached at, and whether anything answers, found by connecting through.
    {:ok, one, html} = live(conn, "/ports/#{listen}")
    assert html =~ "www.example.com:#{listen}"
    {:ok, details, html} = live(conn, "/ports/#{listen}/details")
    assert html =~ "Rails app" and html =~ "beam.smp"

    assert has_element?(
             one,
             ~s|a#open[href^="https://www.example.com:#{listen}/.loopyard/open?ticket="][target="_blank"]|
           )

    # Open to anyone with the link, for a day, said while it is; then not:
    # on its Sharing page, and in that page's row.
    assert has_element?(one, ~s|#port-parts a[data-shell="push"]|, "Only you")
    {:ok, sharing, _html} = live(conn, "/ports/#{listen}/sharing")
    sharing |> element("#anyone-on") |> render_click()
    assert render(sharing) =~ "Anyone with the link can open it"
    shows(one, "Anyone with the link")
    assert Loopyard.Ports.Grants.public?(listen)
    # Then the plain address is what is copied: it opens for anyone.
    assert has_element?(
             sharing,
             ~s|button[id$="-copy"][data-text="https://www.example.com:#{listen}"]|
           )

    sharing |> element("#anyone-off") |> render_click()
    refute Loopyard.Ports.Grants.public?(listen)
    refute render(sharing) =~ "Anyone with the link can open it"

    # Stopping sharing ends the links already given.
    {:ok, ticket} =
      sharing
      |> element("#browser-open")
      |> render()
      |> then(&Regex.run(~r/ticket=([^"&]+)/, &1, capture: :all_but_first))
      |> then(&{:ok, hd(&1)})

    sharing |> element("#stop-sharing") |> render_click()
    assert {:error, :elsewhere} = Loopyard.Ports.Grants.redeem(ticket, listen)

    assert has_element?(one, ~s|#port a[href="/agents/#{agent.id}"]|, "shop")
    shows(one, "Answering")
    assert Loopyard.Ports.health(Loopyard.Ports.get(listen)) == :up

    # What listened there stops: the page says so, and what to do about it.
    :gen_tcp.close(listener)
    assert Loopyard.Ports.health(Loopyard.Ports.get(listen)) == :down
    one |> element("#check") |> render_click()
    shows(one, "Not answering")
    assert render(one) =~ "Nothing is listening on port #{port}"

    # Removed from its page: off the list, and still off when the runner
    # says its ports again; back when the agent registers it again.
    details |> element("#remove") |> render_click()
    assert_redirect(details, "/ports")
    assert Loopyard.Ports.list() == []
    Loopyard.Ports.from_runner(ctx.machine.id, {:ports, LoopyardRunner.Ports.rows()})
    assert Loopyard.Ports.list() == []
    assert {:ok, _} = LoopyardRunner.Ports.open(proc, port, "Rails app")
    [%{listen: listen}] = Loopyard.Ports.list()
    {:ok, one, _html} = live(conn, "/ports/#{listen}")

    {:ok, page, _html} = live(conn, "/agents/#{agent.id}")

    # A dev server is the machine's to serve, not the model's: it is in the
    # machine view, not the agent's.
    eventually(
      fn -> not has_element?(page, "#side-ports") end,
      "no dev servers in the agent view"
    )

    render_click(page, "inspect", %{"view" => "machine"})

    # One row by its name, opening a menu of its ways in: here, in a
    # browser of the person's own, or a link to copy.
    assert has_element?(
             page,
             ~s|#side-ports button[popovertarget="side-port-#{listen}-pop"]|,
             "Rails app"
           )

    assert has_element?(
             page,
             ~s|#side-port-#{listen}-pop a[href^="https://www.example.com:#{listen}/.loopyard/open?ticket="]|,
             "Open"
           )

    assert has_element?(
             page,
             ~s|#side-port-#{listen}-pop a[data-shell="external"][href*=":#{listen}/.loopyard/open?ticket="]|,
             "Open in browser"
           )

    assert has_element?(page, ~s|#side-port-#{listen}-pop [phx-hook="Copy"]|, "Copy link")
    # Its own page, from its menu; and from its machine's page.
    assert has_element?(
             page,
             ~s|#side-port-#{listen}-pop a[href="/ports/#{listen}"]|,
             "About this port"
           )

    {:ok, machine, _html} = live(conn, "/machines/#{ctx.machine.id}")
    assert has_element?(machine, "#to-ports", "1 open")
    {:ok, its_ports, _html} = live(conn, "/machines/#{ctx.machine.id}/ports")
    assert has_element?(its_ports, ~s|#port-#{listen} a[href="/ports/#{listen}"]|, "Rails app")
    # A list in the column, not a grey box of buttons and sentences.
    refute render(element(page, "#side-ports")) =~ LoopyardWeb.UI.Look.box_class()

    # It goes when its agent's process does.
    :ok = Agents.stop(agent.id)
    shows(view, "No ports open yet")
    shows(one, "Loopyard is not serving a port here now")
    eventually(fn -> not has_element?(page, "#side-ports") end, "the agent's ports going")
  end

  test "an account is signed in from the page: the address to open, then the code", %{conn: conn} do
    # Stands in for `claude setup-token`: prints an address, reads a code
    # ended by a carriage return, prints a token made from it.
    line =
      ~S(printf 'Open https://claude.test/oauth/authorize?x=1 \n'; read -d $'\r' code; ) <>
        ~S(printf 'Your token: sk-ant-oat01-%s-0123456789abcdefghij \n' "$code"; sleep 5)

    Application.put_env(:loopyard, :sign_in_command, ["/bin/bash", "-c", line])

    on_exit(fn ->
      Application.delete_env(:loopyard, :sign_in_command)
      Loopyard.SignIn.cancel()
    end)

    before = MapSet.new(Accounts.list(), & &1.id)
    {:ok, view, html} = live(conn, "/accounts/new/claude")
    # Nothing is asked: no name, only the three steps and where they lead.
    refute html =~ ~s(name="name")
    assert html =~ "Copy the code Claude gives you" and html =~ "Paste the code here"
    view |> form("#sign-in-start") |> render_submit()

    shows(view, "Sign in with Claude ↗")
    assert has_element?(view, "#sign-in a[href='https://claude.test/oauth/authorize?x=1']")

    view |> form("#sign-in-code", %{code: "abc123"}) |> render_submit()
    # Signed in, it goes to the new account's own page.
    {path, _flash} = assert_redirect(view, 5_000)
    # Nobody named it, so it is called Claude, or the next one free.
    account = Enum.find(Accounts.list(), &(&1.id not in before))
    assert account.name =~ ~r/^Claude( \d+)?$/
    name = "signed-" <> Loopyard.new_id()
    on_exit(fn -> Accounts.remove(account.id) end)
    # On a Loopyard with no agent yet, signing in is a step of setting it
    # up and leads on to the first agent; after that, to the account.
    assert path in ["/accounts/#{account.id}", "/agents/new"]
    assert {:ok, "sk-ant-oat01-abc123-0123456789abcdefghij"} = Accounts.token(account.id)
    {:ok, _view, html} = live(conn, "/accounts/#{account.id}")
    refute html =~ "sk-ant-oat01"

    # Its own page: renamed there.
    {:ok, page, _html} = live(conn, "/accounts/#{account.id}/settings")
    page |> element("#setting-name-page") |> render_click()
    page |> form("#rename-account", %{name: name <> "-2"}) |> render_submit()
    assert Accounts.get(account.id).name == name <> "-2"
    # Which Claude login it is, is the owner's note: Claude does not say.
    page |> element("#setting-login-page") |> render_click()
    html = page |> form("#note-account", %{login: "me@example.com"}) |> render_submit()
    assert html =~ "me@example.com"
  end

  test "a token pasted into the one box adds an account with no sign-in running, and there is no second token box",
       %{conn: conn} do
    {:ok, view, html} = live(conn, "/accounts/new/claude")
    refute html =~ "account-token"
    refute html =~ "Paste a token instead"
    before = MapSet.new(Accounts.list(), & &1.id)
    token = "sk-ant-oat01-" <> String.duplicate("c", 40)
    view |> form("#sign-in-code", %{code: token}) |> render_submit()
    {path, _flash} = assert_redirect(view)
    account = Enum.find(Accounts.list(), &(&1.id not in before))
    on_exit(fn -> Accounts.remove(account.id) end)
    assert path in ["/accounts/#{account.id}", "/agents/new"]
    assert {:ok, ^token} = Accounts.token(account.id)
  end

  test "another machine joins with one line: the script for its code, and the build", %{
    conn: conn
  } do
    code = Machines.invite()
    script = conn |> get("https://www.example.com:4040/machines/join/#{code}") |> response(200)
    assert script =~ "uname -s"
    assert script =~ "url='https://www.example.com:4040'"
    assert script =~ "key='#{Loopyard.ServerKey.pin()}'"
    link = "--link 'www.example.com:#{Loopyard.RunnerLink.link_port()}'"
    assert script =~ "code='#{code}'"
    assert script =~ "set -eu"
    assert script =~ "scutil --get ComputerName"
    assert script =~ ~s(--path "$HOME")
    assert script =~ ~s(runner install --url "$url" --key "$key" #{link} --name)
    # A code or a name may begin with a dash, so each is given with "=".
    assert script =~ ~s(--name="$name" --path "$HOME" --join="$code")
    # Remote access is off: no way through the relay.
    refute script =~ "--relay"
    assert script =~ "LOOPYARD_RUNNER_FOREGROUND"
    # Every fetch in it is held to the key.
    assert length(Regex.scan(~r/curl /, script)) ==
             length(Regex.scan(~r/curl [^\n]*--pinnedpubkey "\$key"/, script))

    # It reads as a script to sh and to bash.
    file = Path.join(System.tmp_dir!(), "join-#{System.unique_integer([:positive])}.sh")
    File.write!(file, script)
    on_exit(fn -> File.rm(file) end)
    assert {_, 0} = System.cmd("sh", ["-n", file], stderr_to_stdout: true)
    assert {_, 0} = System.cmd("bash", ["-n", file], stderr_to_stdout: true)

    # Fetching it does not spend the code: a preview of the link costs nothing.
    assert conn |> get("https://www.example.com:4040/machines/join/#{code}") |> response(200)

    # A code nobody made, one run out, and one of another kind are not lines.
    assert conn |> get("https://www.example.com:4040/machines/join/nosuchcode") |> response(404)
    old = Loopyard.Links.mint("machine", %{}, -1)
    assert conn |> get("https://www.example.com:4040/machines/join/#{old}") |> response(404)

    # Over plain http the script says why and stops.
    refused = conn |> get("/machines/join/#{code}") |> response(200)
    assert refused =~ "https"
    assert refused =~ "exit 1"
    refute refused =~ code

    assert conn |> get("/download/loopyard-plan9-arm64") |> response(404)
    assert conn |> get("/download/..%2F..%2Fpassword") |> response(404)

    file = Loopyard.path(["downloads", "loopyard-linux-x86_64"])
    File.mkdir_p!(Path.dirname(file))
    File.write!(file, "a build")
    on_exit(fn -> File.rm(file) end)
    assert conn |> get("/download/loopyard-linux-x86_64") |> response(200) == "a build"
  end

  test "signing an account in again takes a token in its one box; removing asks twice", %{
    conn: conn
  } do
    line = ~S(printf 'Open https://claude.test/oauth/authorize?x=1 \n'; sleep 30)
    Application.put_env(:loopyard, :sign_in_command, ["/bin/bash", "-c", line])

    on_exit(fn ->
      Application.delete_env(:loopyard, :sign_in_command)
      Loopyard.SignIn.cancel()
    end)

    {:ok, account} =
      Accounts.add(
        "renew-#{System.unique_integer([:positive])}",
        "sk-ant-oat01-" <> String.duplicate("a", 40)
      )

    on_exit(fn -> Accounts.remove(account.id) end)
    {:ok, view, html} = live(conn, "/accounts/#{account.id}/settings")
    # One box, and only the sign-in's.
    refute html =~ "account-token"
    view |> element("#setting-sign_in-page") |> render_click()
    view |> element("button[phx-click=sign_in]") |> render_click()
    shows(view, "Open Claude sign-in")

    fresh = "sk-ant-oat01-" <> String.duplicate("b", 40)
    view |> form("#sign-in-code", %{code: fresh}) |> render_submit()
    shows(view, "Signed in again")
    refute render(view) =~ fresh
    assert {:ok, ^fresh} = Accounts.token(account.id)

    # Removed with two presses, in the page: the app shows no browser confirm.
    html = view |> element("button[phx-click=remove]") |> render_click()
    assert html =~ "Press again to remove"
    assert Accounts.get(account.id)
    view |> element("button[phx-click=remove]") |> render_click()
    assert_redirect(view, "/inference")
    refute Accounts.get(account.id)
  end

  test "a Claude code copied short says so at once, and the whole one still works", %{conn: conn} do
    # Stands in for Claude turning a short code away and waiting for another.
    line =
      ~S(printf 'Open https://claude.test/oauth/authorize?x=2 \n'; read -d $'\r' code; ) <>
        ~S(printf 'That does not look like the full code. Copy all of it \n'; read -d $'\r' code; ) <>
        ~S(printf 'Your token: sk-ant-oat01-%s-0123456789abcdefghij \n' "$code"; sleep 5)

    Application.put_env(:loopyard, :sign_in_command, ["/bin/bash", "-c", line])

    on_exit(fn ->
      Application.delete_env(:loopyard, :sign_in_command)
      Loopyard.SignIn.cancel()
    end)

    before = MapSet.new(Accounts.list(), & &1.id)
    {:ok, view, _html} = live(conn, "/accounts/new/claude")
    view |> form("#sign-in-start") |> render_submit()
    shows(view, "Sign in with Claude ↗")

    view |> form("#sign-in-code", %{code: "short"}) |> render_submit()
    shows(view, "That is not the whole code")
    # The same sign-in is still there to finish.
    assert has_element?(view, "#sign-in-open")

    view |> form("#sign-in-code", %{code: "whole456"}) |> render_submit()
    assert_redirect(view, 5_000)
    account = Enum.find(Accounts.list(), &(&1.id not in before))
    on_exit(fn -> Accounts.remove(account.id) end)
    assert {:ok, "sk-ant-oat01-whole456-0123456789abcdefghij"} = Accounts.token(account.id)
  end

  test "an account is added by pasting its token, which is never shown back", %{conn: conn} do
    before = MapSet.new(Accounts.list(), & &1.id)
    {:ok, view, html} = live(conn, "/accounts/new/claude")
    # One box takes the code or a token: there is no second form for it.
    refute html =~ "add-account"
    token = "sk-ant-oat01-" <> String.duplicate("z", 40)

    html = view |> form("#sign-in-code", %{code: "sk-ant-short"}) |> render_submit()
    assert html =~ "role=\"alert\""
    view |> form("#sign-in-code", %{code: token}) |> render_submit()
    # Added, it goes back to the accounts; the token is on no page.
    {path, _flash} = assert_redirect(view)
    {:ok, _view, html} = live(conn, "/accounts")
    refute html =~ token

    account = Enum.find(Accounts.list(), &(&1.id not in before))
    assert path in ["/accounts/#{account.id}", "/agents/new"]
    assert {:ok, ^token} = Accounts.token(account.id)
    # Owner-only on disk.
    assert %File.Stat{mode: mode} =
             File.stat!(Loopyard.path(["accounts", account.id <> ".token"]))

    assert Bitwise.band(mode, 0o077) == 0
    Accounts.remove(account.id)
  end

  test "an agent is made from the form and answers in its chat", %{conn: conn} = ctx do
    {:ok, _in_group, in_group} = live(conn, "/agents/new?group=Demo")
    assert in_group =~ "New agent in Demo"
    {:ok, view, html} = live(conn, "/agents/new")
    # Only what has to be chosen is asked: a name and a group can be given later.
    refute html =~ "agent[name]" or html =~ "agent[group]"
    name = "made-#{System.unique_integer([:positive])}"
    folder = Path.join(System.tmp_dir!(), name)
    File.mkdir_p!(Path.join(folder, "inner"))
    on_exit(fn -> File.rm_rf(folder) end)

    # A machine and account are already picked. Models are directly visible
    # and directory listings only open on request.
    assert html =~ "Machine" and html =~ "Sonnet 5.6" and html =~ "Fable 5.2"
    refute has_element?(view, "#found-pop")
    assert has_element?(view, "#new-model-line[popovertarget=new-model-pop]")
    assert has_element?(view, "#new-model [type=radio][checked]")
    assert view |> element(~s(input[name="agent[model]"][checked])) |> has_element?()

    # A folder is walked a level at a time in the one box, and the rest of the
    # form is kept.
    # Folders are walked on the machine Loopyard itself is on.
    here = Machines.local()

    view
    |> form("#new-agent",
      agent: %{machine_id: here.id, folder: folder <> "/", account_id: ctx.a.id, model: "haiku"}
    )
    |> render_change()

    html = render_async(view)

    # The path is written once, in the box, with the way back up in the list.
    assert html =~ "inner" and html =~ ~s(phx-value-path="#{Path.dirname(folder)}")
    refute html =~ "Claude will work in" or html =~ "Used before" or html =~ ~s(aria-label="Path")
    view |> element("#found button", "inner") |> render_click()
    html = render_async(view)
    assert html =~ ~s(value="#{folder}/inner/") and html =~ "No folders in here."
    assert view |> element(~s(input[name="agent[model]"][value=haiku][checked])) |> has_element?()

    view |> form("#new-agent", agent: %{folder: folder <> "/new-one"}) |> render_change()
    assert render_async(view) =~ "Not there yet"

    view
    |> form("#new-agent", agent: %{machine_id: ctx.machine.id, folder: folder <> "/"})
    |> render_change()

    {:error, {:live_redirect, %{to: "/agents/" <> id = path}}} =
      view |> form("#new-agent", agent: %{account_id: ctx.a.id}) |> render_submit()

    on_exit(fn -> Agents.archive(id) end)
    assert %{name: ^name, group: nil, model: "haiku", machine_id: machine} = Agents.get(id)
    assert machine == ctx.machine.id

    {:ok, view, html} = live(conn, path)
    assert html =~ name and html =~ "Nothing yet"

    say(view, "hello from the page")
    shows(view, "hello from the page")

    # The other agents are down the left, this one marked; a run of steps is
    # one line until the owner says to show every step, which is this
    # agent's own choice: kept with it, and no other agent's.
    assert has_element?(view, ~s(nav[aria-label=Agents] a[aria-current=page]), name)
    refute has_element?(view, "#items [data-step-head]")
    refute Agents.get(id).every_step
    {:ok, settings, _} = live(conn, path <> "/details")
    settings |> element("#side-steps-pop button", "Every step") |> render_click()
    assert Agents.get(id).every_step
    assert Loopyard.Settings.get("open_tools") == nil
    refute Enum.any?(Agents.list(), &(&1.id != id and &1.every_step))
    shows(view, "echo: token sk-ant-tok-a-")
    shows(view, ctx.a.name)

    # A command left running after the turn is not "Ready": it is counted.
    say(view, "bg build")
    shows(view, "1 command")
    # What the account has left shows in the bar once Claude has reported it.
    shows(view, "50%")
  end

  test "an agent's machine button opens the column at its Machine view, on a phone as on a desk",
       %{conn: conn} = ctx do
    {agent, browser, _html} = open_agent(conn, ctx)

    assert has_element?(
             browser,
             ~s|#machine-open[href="/agents/#{agent.id}/details?view=machine"]|
           )

    refute has_element?(browser, "#panel[popover]")
    refute has_element?(browser, "#machine-sheet")

    # The app's laptop follows a link to the column as a sheet, and no card
    # of the web's imitates one.
    app = put_req_header(conn, "user-agent", "Mozilla/5.0 LoopyardShell/126")
    {:ok, view, _html} = live(app, "/agents/#{agent.id}")

    assert has_element?(
             view,
             ~s|a#machine-sheet[hidden][data-shell="sheet"][data-shell-item="action"][data-shell-icon="laptopcomputer"][href="/agents/#{agent.id}/details?view=machine"]|
           )

    refute has_element?(view, "#panel[popover]")
    refute has_element?(view, "#machine-open")

    # A wide window has the column's views in its toolbar instead (Hyperkit's
    # inspector views), each a page of the column; the same two in the bar
    # are a phone's alone.
    assert has_element?(view, ~s|a#machine-sheet[data-shell-toolbar="compact"]|)
    assert has_element?(view, ~s|#using[data-shell-toolbar="compact"]|)

    # Two: the agent, named by its model (what matters most), then its machine.
    panes =
      view
      |> render()
      |> LazyHTML.from_document()
      |> LazyHTML.query(~s|button[hidden][data-shell-item="inspector"][data-shell-pane]|)
      |> Enum.map(&(&1 |> LazyHTML.attribute("data-shell-pane") |> hd()))

    assert panes == for(v <- ~w(inference machine), do: "/agents/#{agent.id}/side?view=#{v}")

    assert has_element?(
             view,
             ~s|[data-shell-inspector][data-shell-pane="/agents/#{agent.id}/side?view=inference"]|
           )

    refute has_element?(browser, ~s|[data-shell-item="inspector"][data-shell-pane]|)

    # The sheet itself: the machine's view, no conversation, and what the
    # conversation shows set in the other view.
    {:ok, page, html} = live(app, "/agents/#{agent.id}/details?view=machine")
    assert html =~ ~s(data-shell-present="sheet")
    assert has_element?(page, "#machine-head")
    assert has_element?(page, "#archive-side", "Archive agent")
    # No window to set beside this one on a phone.
    refute has_element?(page, "#chat-only")
    refute has_element?(page, "#items")
    refute has_element?(page, "form#box")

    assert has_element?(
             view,
             ~s|#using[data-shell-href="/agents/#{agent.id}/details?view=inference"]|
           )

    {:ok, page, _html} = live(app, "/agents/#{agent.id}/details?view=inference")
    page |> element("#side-steps-pop button", "Every step") |> render_click()
    assert Agents.get(agent.id).every_step

    # The settings' own page is gone; its address still leads somewhere.
    assert redirected_to(get(app, "/agents/#{agent.id}/settings")) ==
             "/agents/#{agent.id}/details?view=machine"
  end

  test "an agent is archived from the end of its own settings", %{conn: conn} = ctx do
    agent = agent(ctx)
    {:ok, view, _} = live(conn, "/agents/#{agent.id}/details?view=machine")
    assert has_element?(view, "#archive-side[data-confirm]", "Archive agent")
    view |> element("#archive-side") |> render_click()
    assert_push_event(view, "shell-close", %{to: "/"})
    assert Agents.get(agent.id).archived
  end

  test "archived from its settings in the app, every page of the agent says it is done and none goes anywhere",
       %{conn: conn} = ctx do
    {agent, browser, _html} = open_agent(conn, ctx)
    app = put_req_header(conn, "user-agent", "Mozilla/5.0 LoopyardShell/133")
    {:ok, chat, _html} = live(app, "/agents/#{agent.id}")
    {:ok, settings, html} = live(app, "/agents/#{agent.id}/details?view=machine")

    assert html =~ ~s(data-shell-present="sheet")

    settings |> element("#archive-side") |> render_click()
    assert Agents.get(agent.id).archived

    # The settings' window closes, and so does what holds the conversation:
    # neither turns into another page (a settings window went to Home and
    # became a second main window, 2026-12-14).
    assert_push_event(settings, "shell-close", %{to: "/"})
    # With nothing holding the conversation (a Mac's main window) its way
    # out is Home, never the list of agents, which is the sidebar's own
    # page and left the window with no sidebar.
    assert_push_event(chat, "shell-close", %{to: "/"})
    refute_redirected(settings, "/")
    refute_redirected(chat, "/")
    # A browser hears the same, has nothing to close, and goes to the list.
    assert_push_event(browser, "shell-close", %{to: "/"})
  end

  test "a picture of the conversation is replied to in the message box", %{conn: conn} = ctx do
    {agent, view, _html} = open_agent(conn, ctx)
    say(view, "shot please")
    shows(view, "here is the screenshot")

    [_, sha] = Regex.run(~r|/agents/#{agent.id}/artifacts/([0-9a-f]{64})|, render(view))
    reply = ~p"/agents/#{agent.id}/pictures/#{sha}/reply"

    # In a browser the picture opens whole over the conversation, at its own
    # address, with the way back and Reply. Nothing is about a picture
    # until it is replied to.
    picture = ~p"/agents/#{agent.id}/pictures/#{sha}"
    refute has_element?(view, "#about")
    view |> element(~s|#items a[href="#{picture}"]|) |> render_click()
    assert_patch(view, picture)
    assert has_element?(view, ~s|#detail #look img[src="/agents/#{agent.id}/artifacts/#{sha}"]|)
    assert has_element?(view, ~s|#detail a[data-look-close][href="/agents/#{agent.id}"]|)
    # Torn out: the same address in a window of its own.
    assert has_element?(
             view,
             ~s|#detail a[data-look-window][target="_blank"][href$="#{picture}"]|
           )

    assert has_element?(view, "#composer")
    refute has_element?(view, "#about")

    # Reply puts it in the message box, and the picture over the page is gone.
    view |> element(~s|#detail a[data-look-reply][href="#{reply}"]|) |> render_click()
    assert_patch(view, reply)
    refute has_element?(view, "#detail")

    # The conversation is still there; the picture is over what is typed,
    # with the way to the file and the way back out.
    assert has_element?(view, "#items [data-kind=user]", "shot please")

    assert has_element?(
             view,
             ~s|#composer [data-dropbox][data-about] #about[data-about="#{sha}"]|
           )

    assert has_element?(view, ~s|#about a[href="/agents/#{agent.id}/artifacts/#{sha}"] img|)
    # Drawn from a copy the size the box needs, never the original.
    assert has_element?(
             view,
             ~s|#about img[src="/agents/#{agent.id}/artifacts/#{sha}?w=960"][srcset]|
           )

    assert has_element?(view, ~s|#about a[href="/agents/#{agent.id}"]|)
    # The caret goes to the message box with it, to type the reply at once.
    assert has_element?(view, ~s|#about[phx-mounted*="focus"][phx-mounted*="#composer textarea"]|)

    # With nothing written, nothing goes: the picture is not a message.
    before = length(Agents.conversation(agent.id).items)
    say(view, "  ")
    assert length(Agents.conversation(agent.id).items) == before

    # What is written goes with the picture, and the agent is told it is one
    # it showed. The page has the words and the picture, not that line.
    say(view, "make this one darker")
    shows(view, "make this one darker")

    item = Enum.find(Agents.conversation(agent.id).items, &(&1[:text] == "make this one darker"))
    assert [%{sha: ^sha, about: true}] = item.images

    assert has_element?(
             view,
             ~s|#items [data-about] img[src^="/agents/#{agent.id}/artifacts/#{sha}"]|
           )

    refute render(view) =~ "the person is looking at"

    assert Loopyard.Agents.Log.read(agent.id)
           |> Enum.any?(fn entry ->
             match?(%{"k" => "in", "m" => %{"message" => %{"content" => [_ | _]}}}, entry) and
               Enum.any?(
                 entry["m"]["message"]["content"],
                 &Loopyard.Inference.About.note?(&1["text"])
               )
           end)

    # Said once: the picture left the box with the message, and the next
    # message is about nothing.
    assert_patch(view, ~p"/agents/#{agent.id}")
    refute has_element?(view, "#about")
    say(view, "and thanks")
    shows(view, "and thanks")
    item = Enum.find(Agents.conversation(agent.id).items, &(&1[:text] == "and thanks"))
    assert item[:images] in [nil, []]

    # The ✕ takes it out unsent, back to the plain conversation.
    view |> element(~s|#items a[id$="-about-#{sha}"]|) |> render_click()
    view |> element("[data-look-reply]") |> render_click()
    assert has_element?(view, "#about")
    view |> element(~s|#about a[href="/agents/#{agent.id}"]|) |> render_click()
    assert_patch(view, ~p"/agents/#{agent.id}")
    refute has_element?(view, "#about")

    # A picture the conversation does not have is no picture to reply to.
    {:ok, other, _html} =
      live(conn, ~p"/agents/#{agent.id}/pictures/#{String.duplicate("0", 64)}/reply")

    refute has_element?(other, "#about")
    assert has_element?(other, "#composer")

    # In the app a press on a picture is the system viewer's: a picture
    # alone, not a link, with nothing drawn on it.
    app =
      build_conn()
      |> Loopyard.TestSession.conn()
      |> put_req_header("user-agent", "Mozilla/5.0 LoopyardShell/25")

    {:ok, in_app, _html} = live(app, ~p"/agents/#{agent.id}")
    assert has_element?(in_app, ~s|#items [data-pictures] > img[id$="-#{sha}"][srcset]|)
    refute has_element?(in_app, "#items [data-pictures] a")

    # The viewer has Reply for it: the picture names a link of the page,
    # never seen there, which the viewer draws and presses. It leads to the
    # picture in the message box.
    [_, link] = Regex.run(~r|data-shell-actions="([^"]+-#{sha}-reply)"|, render(in_app))

    assert has_element?(
             in_app,
             ~s|#items div[hidden] > a##{link}[href="#{reply}"][data-shell-icon]|,
             "Reply"
           )

    in_app |> element("#" <> link) |> render_click()
    assert_patch(in_app, reply)
    assert has_element?(in_app, "#about > div > img")
  end

  test "a run of steps is one line that opens the turn it is in", %{conn: conn} = ctx do
    {agent, view, _html} = open_agent(conn, ctx)
    say(view, "shot please")
    shows(view, "here is the screenshot")

    # In the conversation the steps are counted, not drawn; a picture one of
    # them made still shows.
    html = render(view)
    assert html =~ "Read 1 file" and html =~ ~s(<img src="/agents/#{agent.id}/artifacts/)
    refute has_element?(view, "#items details")
    refute has_element?(view, "#detail")
    refute has_element?(view, "#items [data-step-head]")

    # Told to show every step from another page of the agent (the app's
    # details are one), this page draws each: a line saying what it was,
    # drawn as its own window draws it, with no card around it. Told back,
    # the run is one line again.
    Agents.set_every_step(agent.id, true)
    assert render(view) =~ "data-step-head"
    assert has_element?(view, "#items [data-step-head]", "Read")
    assert has_element?(view, "#items [data-step-head] [data-popout] svg.popout-sign")
    refute has_element?(view, "#items details[open]")
    Agents.set_every_step(agent.id, false)
    html = render(view)
    assert html =~ "Read 1 file"
    refute html =~ "data-step-head"

    # The line leads to the turn: the message that began it and every step.
    [path] = Regex.run(~r|/agents/#{agent.id}/turns/[A-Za-z0-9_-]+|, html)
    # It opens in a window of its own: the app's window (a sheet on a phone
    # or an iPad), a browser's tab. The sign can hide independently of the
    # status icon, and the whole row remains a link.
    assert has_element?(view, "#items [data-turn-card] [data-popout] svg.popout-sign")

    assert has_element?(
             view,
             ~s(#items a[href="#{path}"][data-shell="window"][target="_blank"][data-popout] svg.popout-sign)
           )

    {:ok, direct, _html} = live(conn, path)

    # A page of the turn alone, written out like a programming book: what
    # was asked, each step drawn whole (no card, nothing folded), what
    # Claude said. No column beside it in a browser either: it stands in a
    # tab of its own, with the way back to the agent.
    assert has_element?(direct, "#turn [data-kind=user]", "shot please")
    assert has_element?(direct, "#turn [data-kind=tool]", "shot.png")
    refute has_element?(direct, "#turn details")
    assert has_element?(direct, "#turn [data-kind=text]", "here is the screenshot")
    refute has_element?(direct, "[data-shell-sidebar]")
    refute has_element?(direct, "#composer")
    assert has_element?(direct, ~s(a[data-shell-item="back"][href="/agents/#{agent.id}"]))
    refute has_element?(direct, "[data-shell-present]")
    assert page_title(direct) =~ "shot please"

    # It opens on its end and keeps to it, as the conversation does, and
    # scrolled away a button leads back down.
    assert has_element?(direct, ~s(#conversation[phx-hook="Scroll"] #turn))
    assert has_element?(direct, ".to-latest button[data-bottom] [data-fresh-label]", "New")

    # On its own page its link goes to the system's share sheet.
    assert has_element?(
             direct,
             ~s(button[phx-hook="ShareLink"][data-url^="http://www.example.com/agents/#{agent.id}/turns/"])
           )

    # In the app: a window of its own (or a sheet, which each of its pages
    # declares), with no column, no way back (the window closes, the sheet
    # is put away), and Share and Open in browser in its toolbar.
    app_turn =
      build_conn()
      |> Loopyard.TestSession.conn()
      |> put_req_header("user-agent", "Mozilla/5.0 LoopyardShell/25")

    {:ok, in_app, _html} = live(app_turn, path)
    assert has_element?(in_app, ~s([data-shell-present="sheet"] #turn))
    refute has_element?(in_app, "[data-shell-sidebar]")
    refute has_element?(in_app, ~s([data-shell-item="back"]))
    assert has_element?(in_app, ~s(button[hidden][data-shell-item="share"][phx-hook="ShareLink"]))
    assert has_element?(in_app, ~s(a[hidden][data-shell-item="browser"][data-shell="external"]))

    # In a browser a picture is a link to the picture file, as any web page
    # links an image: the browser shows it, and Back is back. No viewer of
    # our own (Brad, 2026-12-13: "do NOT emulate the operating system").
    [_, sha] = Regex.run(~r|/agents/#{agent.id}/artifacts/([0-9a-f]{64})"|, render(direct))
    picture = ~p"/agents/#{agent.id}/pictures/#{sha}"
    file = ~p"/agents/#{agent.id}/artifacts/#{sha}"

    # Each picture keeps an id of its own, so the steps that follow it patch
    # around it rather than putting a fresh one in that loads again.
    assert has_element?(direct, ~s|[id$="-pictures"] a[id$="-#{sha}"][href="#{file}"]|)
    assert has_element?(direct, ~s(#turn a[href="#{file}"] img))
    refute has_element?(direct, ~s(#turn a[href="#{picture}"]))

    # The picture's own address, in a browser, is the conversation with the
    # picture whole over it.
    {:ok, whole, _html} = live(conn, picture)
    assert has_element?(whole, ~s|#detail #look img[src="#{file}"]|)

    # The app's pages are marked as such before anything is drawn, so they
    # leave no room for a browser bar.
    app =
      build_conn()
      |> Loopyard.TestSession.conn()
      |> put_req_header("user-agent", "Mozilla/5.0 LoopyardShell/20")

    assert app |> get(picture) |> html_response(200) =~ ~s(<html lang="en" class="app">)

    # The app's window for it shows only it: no columns, no box to write in
    # and no bar of buttons in the page. Its toolbar has Share
    # and the way to the browser, each clicking what the page marks for it.
    {:ok, window, _html} =
      live(put_req_header(app, "user-agent", "Mozilla/5.0 LoopyardShell/25"), picture)

    assert has_element?(window, ~s(#look section#p-#{sha} img))
    refute has_element?(window, "#composer")
    refute has_element?(window, "#close-turn")
    refute has_element?(window, ~s([data-shell-item="sidebar"]))
    refute has_element?(window, ~s([data-shell-item="inspector"]))

    # Nothing to step through: one thing, in a window of its own.
    refute has_element?(window, ~s([data-shell-item="earlier"]))
    refute has_element?(window, "[data-look-step]")

    agent_page = String.replace(picture, ~r|/pictures/.*|, "")

    # The app shows a picture itself (Quick Look), from the original; a
    # browser follows the same link to the picture's page.
    {:ok, looks, _html} = live(app, agent_page)

    # A picture alone, not a link: Hyperkit opens it, at the largest size
    # it offers.
    refute has_element?(looks, ~s|#items a[href="#{picture}"]|)
    assert has_element?(looks, ~s|#items [data-pictures] > img[id$="-#{sha}"][srcset]|)

    for item <- ["share", "browser"] do
      assert has_element?(
               window,
               ~s([data-shell-chrome="header"] button[hidden][data-shell-item="#{item}"][data-look-do="#{item}"])
             )
    end

    assert has_element?(
             window,
             ~s(#p-#{sha} a[data-slide-share][download][href="/agents/#{agent.id}/artifacts/#{sha}"])
           )

    assert has_element?(window, ~s(#p-#{sha} a[data-slide-browser][data-shell="external"]))

    # The app's wide window: its toolbar shows and hides the two columns and
    # opens the agent's machine, by clicking what the page marks for it. A
    # new agent is the column's plus; home is the column's top.
    newer = put_req_header(app, "user-agent", "Mozilla/5.0 LoopyardShell/25")
    {:ok, wide, _html} = live(newer, agent_page)

    assert has_element?(wide, ~s(button[hidden][data-shell-item="sidebar"]))
    assert has_element?(wide, ~s(button[hidden][data-shell-item="inspector"]))
    assert has_element?(wide, ~s(a[hidden][data-shell-item="action"][data-shell="sheet"]))
    refute has_element?(wide, ~s([data-shell-item="home"]))
    assert has_element?(wide, ~s(aside[data-side]))

    {:ok, sheet, _html} = live(app, picture)

    assert has_element?(sheet, ~s(#look section#p-#{sha} img))
    refute has_element?(sheet, ~s(#items [id^="i-"]))
    refute has_element?(sheet, "#earlier")

    assert has_element?(sheet, ~s([data-shell-item="share"]))

    render_patch(sheet, ~p"/agents/#{agent.id}")
    assert has_element?(sheet, ~s(#items [id^="i-"]))
    assert has_element?(sheet, "#composer")
  end

  test "steps are counted by kind, and a stack stands as its worst step does" do
    alias LoopyardWeb.Chat.Stack

    tool = fn id, name, status ->
      %{id: id, kind: :tool, name: name, status: status, input: %{}}
    end

    items = [
      %{id: "u:1", kind: :user, text: "go"},
      %{id: "k:1", kind: :thinking, text: "hm"},
      tool.("t:1", "Bash", :ok),
      tool.("t:2", "Bash", :ok),
      tool.("t:3", "Edit", :error),
      %{id: "x:1", kind: :text, text: "done"},
      tool.("t:4", "mcp__x__y", :running)
    ]

    assert {[%{kind: :user}, %{kind: :stack} = first, %{kind: :text}, %{kind: :stack} = second],
            stacks, in_stack, last} = Stack.fold(items)

    assert Stack.summary(first) == "1 edit failed, ran 2 commands"
    assert Stack.status(first) == :error
    assert Stack.summary(second) == "Used 1 tool" and Stack.status(second) == :running
    assert last == second.id and map_size(stacks) == 2 and in_stack["t:3"] == first.id
    assert Stack.summary(Stack.new(%{id: "k:2", kind: :thinking, text: "hm"})) == "Thought"
  end

  test "Codex groups name failed Loopyard calls separately from successful shell commands" do
    alias Loopyard.Inference.Reader
    alias LoopyardWeb.Chat.Stack

    items =
      for {command, status} <- [
            {"pwd", :ok},
            {"loopyard: health", :error},
            {"loopyard: confirm", :error},
            {"git status", :ok},
            {"loopyard: list_agents", :error}
          ] do
        block = %{
          "type" => "tool_use",
          "name" => "Bash",
          "id" => command,
          "input" => %{"command" => command, "description" => command}
        }

        message = %{
          "type" => "assistant",
          "message" => %{"id" => "acp-tool-exec-1", "content" => [block]}
        }

        {_, [{:put, item}]} =
          Reader.read(%Reader{}, %{"k" => "out", "n" => 1, "t" => 1, "m" => message})

        %{item | status: status}
      end

    assert [_, %{name: "mcp__loopyard__health"} | _] = items
    {[stack], _, _, _} = Stack.fold(items)
    assert Stack.summary(stack) == "3 Loopyard calls failed, ran 2 commands"
    assert Stack.status(stack) == :error
    assert Stack.summary(Stack.new(%{hd(items) | status: :error})) == "1 command failed"
  end

  test "a screenshot shows in the chat and is served only by its hash", %{conn: conn} = ctx do
    {agent, view, _html} = open_agent(conn, ctx)
    say(view, "shot please")
    shows(view, "here is the screenshot")

    assert [_, path] =
             Regex.run(
               ~r|<img src="(/agents/#{agent.id}/artifacts/[0-9a-f]{64})\?w=960"|,
               render(view)
             )

    # Its room is kept before it loads, so nothing under it jumps.
    assert render(view) =~ ~s|width="1" height="1"|
    assert render(view) =~ "aspect-ratio: 1 / 1"

    image = get(conn, path)
    assert image.status == 200
    assert get_resp_header(image, "content-type") == ["image/png"]
    assert get_resp_header(image, "x-content-type-options") == ["nosniff"]
    assert <<0x89, "PNG", _::binary>> = image.resp_body

    # Saved or shared, it has a short name with its kind's ending.
    sha = Path.basename(path)

    assert get_resp_header(image, "content-disposition") ==
             [~s|inline; filename="loopyard-#{String.slice(sha, 0, 8)}.png"|]

    other = agent(ctx)
    assert get(conn, ~p"/agents/#{other.id}/artifacts/#{sha}").status == 404
    assert get(conn, ~p"/agents/#{agent.id}/artifacts/#{String.duplicate("0", 64)}").status == 404
    assert get(conn, "/agents/#{agent.id}/artifacts/..%2Fagent.json").status == 404
    assert get(conn, "/agents/..%2F..%2Faccounts/artifacts/#{sha}").status == 404
  end

  test "an agent's columns are pages of their own, for the app's split", %{conn: conn} = ctx do
    {agent, view, _html} = open_agent(conn, ctx)

    # The page names them: the agents to the left, its details to the right.
    assert has_element?(view, ~s|aside[data-shell-sidebar][data-shell-pane="/agents"]|)

    assert has_element?(
             view,
             ~s|aside[data-shell-inspector][data-shell-pane="/agents/#{agent.id}/side?view=inference"]|
           )

    # The details alone: the agent's settings, and no conversation.
    say(view, "hello")
    shows(view, "hello")
    {:ok, side, html} = live(conn, ~p"/agents/#{agent.id}/side")
    refute has_element?(side, "#composer")
    refute html =~ "hello"
    assert has_element?(side, "#side-account") or html =~ "Inference"
    # A browser switches the column's two views from the top right,
    # Keynote's way: the agent, named in its button by its model (the part
    # that matters most), then its machine. The model view is all about the
    # model; the process, the group, sharing and archiving are the machine's.
    assert has_element?(view, ~s(#view-inference[data-inspect="inference"][aria-pressed="true"]))
    refute has_element?(view, "#view-agent")

    assert view
           |> element("#views")
           |> render()
           |> then(&Regex.scan(~r/data-inspect=/, &1))
           |> length() == 2

    assert has_element?(view, "#inference-side [data-runs-on]")
    assert has_element?(view, "#agent-view-inference #agent-conversation")
    # The account's own page, from the menu its line opens.
    assert has_element?(view, ~s|#inference-side-pop a[href^="/accounts/"][data-shell="push"]|)
    refute has_element?(view, "#agent-restart")
    refute has_element?(view, "#agent-group")
    refute has_element?(view, "#agent-name")
    refute has_element?(view, "#archive-side")
    refute has_element?(view, "#agent-view-inference #inference-side-pop")
    # The Machine view is headed by the machine; the agent's process, its
    # group (a row with a menu; the name is changed in the head), who may
    # watch, and archiving it come after the machine's own rows.
    render_click(element(view, "#view-machine"))
    assert has_element?(view, "#machine-head")
    assert has_element?(view, "#agent-view-machine #agent-restart")
    assert has_element?(view, "#agent-view-machine #agent-group")
    assert has_element?(view, "#side-group-pop")
    assert has_element?(view, "#agent-view-machine #agent-name", "Watching")
    assert has_element?(view, "#agent-view-machine #archive-side")
    refute has_element?(view, "#agent-conversation")
    refute has_element?(view, "#model-side-pop")

    # The app's column is a page whose view is in its address; the old
    # Agent view's address lands on the one that took it in.
    {:ok, side, _html} = live(conn, ~p"/agents/#{agent.id}/side?view=agent")
    assert has_element?(side, "#agent-view-inference")
    assert has_element?(side, "#model-side-pop [role=menuitemradio]")
    {:ok, side, _html} = live(conn, ~p"/agents/#{agent.id}/side?view=machine")
    assert has_element?(side, "#agent-view-machine")
  end

  # Both side columns speak one language, in the app's panes and in a
  # browser alike: a head with a mark, groups headed in the label voice,
  # rows that open where things change. No native select, no grey box, no
  # heading in a size of its own (ui-build, "Side columns").
  test "every view of the right column is built from the shared side parts",
       %{conn: conn} = ctx do
    agent = agent(ctx)

    for view <- ~w(inference machine agent) do
      {:ok, _side, html} = live(conn, ~p"/agents/#{agent.id}/side?view=#{view}")
      refute html =~ "<select", "#{view}: a native select in a column"
      refute html =~ LoopyardWeb.UI.Look.box_class(), "#{view}: a grey box in a column"
      refute html =~ ~r/<h[1-6][^>]*class="[^"]*\btext-(lead|title)\b/, "#{view}: a big heading"
    end
  end

  test "where the app draws the columns as panes, the page's copies stay empty",
       %{conn: conn} = ctx do
    agent = agent(ctx)
    {:ok, view, _html} = live(conn, ~p"/agents/#{agent.id}")
    assert find_live_child(view, "rail")
    assert has_element?(view, "aside[data-shell-inspector] > div")

    {:ok, view, _html} =
      conn |> put_connect_params(%{"panes" => true}) |> live(~p"/agents/#{agent.id}")

    # Still named, so the app knows which pages its split shows; not filled.
    assert has_element?(view, ~s|aside[data-shell-sidebar][data-shell-pane="/agents"]|)
    assert has_element?(view, "aside[data-shell-inspector][data-shell-pane]")
    refute find_live_child(view, "rail")
    refute has_element?(view, "aside[data-shell-inspector] > div")
    assert has_element?(view, "#composer")
  end

  test "the agents' page, as the app's sidebar, lights the agent beside it",
       %{conn: conn} = ctx do
    agent = agent(ctx)
    {:ok, page, _html} = live(conn, ~p"/agents")
    rail = find_live_child(page, "rail")
    row = ~s|a[href="/agents/#{agent.id}"]|
    name = row <> " span.text-body.font-medium"
    refute has_element?(rail, row <> "[aria-current=page]")
    assert has_element?(rail, name, agent.name)

    rail |> element("#switcher-nav") |> render_hook("main_at", %{"path" => "/agents/#{agent.id}"})
    assert has_element?(rail, row <> "[aria-current=page]")
    assert has_element?(rail, name, agent.name)
    # Its rows still open beside it, never in the sidebar itself.
    assert has_element?(rail, ~s|a[href="/agents/#{agent.id}"][data-shell="push"]|)
    assert has_element?(rail, ~s|a#rail-home[data-shell="push"]|)
  end

  test "a hand-off to another agent waits on its card, showing whom and every word",
       %{conn: conn} = ctx do
    {_agent, view, _html} = open_agent(conn, ctx)

    say(view, "handoff")
    shows(view, "Claude wants to send a message to another agent")

    assert has_element?(
             view,
             "[data-handoff] button[phx-value-answer=allow]",
             "Send to remote-access"
           )

    assert has_element?(view, "[data-handoff] blockquote", "Keep the hosts in iCloud Keychain.")
    # Over the message box it is only said, and led to: it is sent from
    # where the whole of it shows.
    assert has_element?(view, "#asks", "Claude wants to send a message to remote-access")
    refute has_element?(view, "#asks button[phx-value-answer=allow]")
    assert has_element?(view, "#asks a", "Show")

    view |> element("[data-handoff] button[phx-value-answer=deny]") |> render_click()
    shows(view, "you said no")
    assert has_element?(view, "[data-handoff]", "Not sent.")
    refute has_element?(view, "#asks")
  end

  test "a hand-off can be sent to another agent than the one Claude named", %{conn: conn} = ctx do
    other = agent(ctx, %{"name" => "Design"})
    {:ok, codex} = Accounts.add_codex("Codex", "sk-proj-" <> String.duplicate("x", 40))
    on_exit(fn -> Accounts.remove(codex.id) end)
    incompatible = agent(ctx, %{"name" => "Other harness", "account_id" => codex.id})
    {agent, view, _html} = open_agent(conn, ctx, %{"name" => "Remote"})

    say(view, "handoff")
    shows(view, "Claude wants to send a message to another agent")

    # The menu lists the agents here, never the one sending it.
    [rid] = for %{kind: :permission, request_id: rid} <- Agents.view(agent.id).items, do: rid

    assert has_element?(
             view,
             "#to-menu-#{rid} [role=menuitemradio], #to-menu-#{rid} button",
             "Design"
           )

    refute has_element?(view, "#to-menu-#{rid}", "Remote")
    refute has_element?(view, "#to-menu-#{rid}", "Other harness")

    assert {:error, _} =
             Agents.readdress(agent.id, rid, Loopyard.Claude.session_name(incompatible))

    render_hook(view, "readdress", %{"id" => rid, "to" => Loopyard.Claude.session_name(other)})
    shows(view, "Send to Design")

    view |> element("[data-handoff] button[phx-value-answer=allow]") |> render_click()
    shows(view, "Sent.")

    # What went to Claude: the message, addressed to the agent picked.
    sent =
      Loopyard.Agents.Log.read(agent.id)
      |> Enum.find_value(fn e -> get_in(e, ["m", "response", "response", "updatedInput"]) end)

    assert sent["to"] == Loopyard.Claude.session_name(other)
    assert sent["message"] =~ "Keep the hosts in iCloud Keychain."
  end

  test "the column's foot: a new agent in words and the app in a browser, over the list and nothing more" do
    foot =
      render_component(&LoopyardWeb.UI.Rail.rail_foot/1, agents: [%{id: "a1", name: "Atlas"}])

    assert foot =~ ~s(id="rail-new-agent") and foot =~ "New agent"
    assert foot =~ ~r/id="rail-app"[^>]*browser-only/
    # Two things to press, and nothing said about anyone.
    assert foot |> LazyHTML.from_fragment() |> LazyHTML.query("a") |> Enum.count() == 2
    refute foot =~ "<p " or foot =~ "Atlas"
  end

  test "a question is answered from its card, a permission from its buttons",
       %{conn: conn} = ctx do
    {_agent, view, _html} = open_agent(conn, ctx)

    say(view, "ask me")
    shows(view, "Which color?")

    request =
      view
      |> element("form[phx-submit=answer_question] input[name=request_id]")
      |> render()
      |> then(&Regex.run(~r/value="([^"]+)"/, &1))
      |> List.last()

    # Held over the message box too, however far the conversation moves on.
    assert has_element?(view, "#asks", "Which color?")
    assert has_element?(view, ~s|#asks a[href$="?at=ask-#{request}"]|, "Answer")
    # The whole bar is that link.
    assert has_element?(view, "#asks [data-ask].relative a[class~='after:inset-0']")
    # The way to its card leads to the card: the page marks it.
    view |> element("#asks a") |> render_click()
    assert has_element?(view, "#i-ask-#{request}")
    assert render(view) =~ "#i-ask-#{request} {"

    # Sent with nothing in it, it says so under the button, not in a flash
    # at the top a phone's keys hide, and the question stays.
    view |> form("#form-" <> request) |> render_submit()

    assert has_element?(
             view,
             "#form-#{request} [role=alert]",
             "Pick an answer or type one first."
           )

    view
    |> form("#form-" <> request, %{"choice" => %{"0" => ["Blue"]}})
    |> render_submit()

    shows(view, "you answered")
    assert render(view) =~ "Blue"
    refute has_element?(view, "form[phx-submit=answer_question]")
    refute has_element?(view, "#asks")

    say(view, "permit this")
    shows(view, "Claude wants to use Bash")
    # Allow and Deny stand over the link the bar is.
    assert has_element?(view, "#asks button.relative.z-10[phx-value-answer=allow]")
    view |> element("#asks button[phx-value-answer=deny]") |> render_click()
    shows(view, "you said no")
    shows(view, "Denied.")
    refute has_element?(view, "#asks")
  end

  test "a message typed while a question waits is a reply of its own, not every answer",
       %{conn: conn} = ctx do
    {_agent, view, _html} = open_agent(conn, ctx)

    say(view, "ask me")
    shows(view, "Which color?")

    say(view, "purple, and keep it subtle")

    # The question lets go, saying how, and the words are a message of
    # their own in the conversation (they used to vanish into each answer).
    shows(view, "Answered in a message.")
    refute has_element?(view, "form[phx-submit=answer_question]")
    assert has_element?(view, "#items", "purple, and keep it subtle")
  end

  test "the agent is moved to another account from its panel", %{conn: conn} = ctx do
    {agent, view, _html} = open_agent(conn, ctx)
    say(view, "slow build")
    shows(view, "A long build")

    {:ok, settings, _} = live(conn, "/agents/#{agent.id}/details?view=inference")

    assert has_element?(
             settings,
             "#inference-side-pop",
             "Switching accounts can interrupt this turn."
           )

    assert has_element?(
             view,
             "#using-menu-account",
             "Switching accounts can interrupt this turn."
           )

    # Every account as the same menu as elsewhere, each with its week as a
    # bar; the one in use ticked, another a tap that moves it.
    assert has_element?(
             settings,
             ~s|#inference-side-pop [data-account-choice="#{ctx.a.id}"][aria-checked=true]|
           )

    assert has_element?(
             settings,
             ~s|#inference-side-pop [data-account-choice="#{ctx.b.id}"] [data-account-use]|
           )

    settings
    |> element(~s|#inference-side-pop [data-account-choice="#{ctx.b.id}"][phx-value-mode=drain]|)
    |> render_click()

    shows(view, "Moved from #{ctx.a.name} to #{ctx.b.name}.")
    # One card, in the wait card's frame: the account it left, then the one
    # it went to; the start on the new account is the move's own, unsaid.
    assert has_element?(view, "[data-moved] .placard", "Moved to another account")
    shows(view, "token sk-ant-tok-b-")
    refute render(view) =~ "Started on #{ctx.b.name}."
    assert Agents.get(agent.id).account_id == ctx.b.id

    eventually(fn ->
      has_element?(
        settings,
        ~s|#inference-side-pop [data-account-choice="#{ctx.b.id}"][aria-checked=true]|
      )
    end)
  end

  test "the agent is moved from the account sheet, which says so until it lands",
       %{conn: conn} = ctx do
    {agent, _view, _html} = open_agent(conn, ctx)
    {:ok, sheet, _html} = live(conn, "/agents/#{agent.id}/account")
    # It says it is a sheet: a page in a sheet that does not is taken by the
    # app as where the sheet's flow ends, and opened in the main window.
    assert has_element?(sheet, ~s|#account-sheet[data-shell-present="sheet"]|)
    refute has_element?(sheet, "#account-sheet", "Switching accounts can interrupt this turn.")
    {:ok, model, _html} = live(conn, "/agents/#{agent.id}/model")
    assert has_element?(model, ~s|#model-sheet[data-shell-present="popover"]|)
    assert has_element?(model, "#model-sheet-account summary", ctx.a.name)
    assert has_element?(sheet, ~s|[data-account-choice="#{ctx.a.id}"][aria-checked=true]|)

    sheet |> element(~s|[data-account-choice="#{ctx.b.id}"]|) |> render_click()

    eventually(fn -> Agents.get(agent.id).account_id == ctx.b.id end, "the move")

    eventually(
      fn ->
        has_element?(sheet, ~s|[data-account-choice="#{ctx.b.id}"][aria-checked=true]|) and
          has_element?(model, "#model-sheet-account summary", ctx.b.name)
      end,
      "the account sheet and open resource menu following the move"
    )
  end

  test "a message is rewound: it and what came after leave, and Claude carries on from before it",
       %{conn: conn} = ctx do
    {agent, view, _html} = open_agent(conn, ctx)
    say(view, "first thing")
    shows(view, "turn 1")
    say(view, "meant for another agent")
    shows(view, "turn 2")

    wrong =
      Agents.view(agent.id).items
      |> Enum.find(&(&1.kind == :user and &1.text == "meant for another agent"))

    # Asked where the message box is, not in a window: what goes, what Claude
    # keeps, what stays.
    refute has_element?(view, "#rewind-here")
    view |> element(~s|#items button[data-rewind="#{wrong.n}"]|) |> render_click()

    assert has_element?(
             view,
             ~s|#items > [data-rewind-start] #rewind-here|,
             "Rewind to here"
           )

    assert has_element?(view, "#rewind-here", "1 message")

    # Cancel leaves everything as it was.
    view |> element("#rewind-here button", "Cancel") |> render_click()
    refute has_element?(view, "#rewind-here")
    refute has_element?(view, "[data-rewind-start]")
    assert render(view) =~ "meant for another agent"

    view |> element(~s|#items button[data-rewind="#{wrong.n}"]|) |> render_click()
    view |> element(~s|button[data-rewind-confirm="#{wrong.n}"]|) |> render_click()

    eventually(fn -> not (render(view) =~ "meant for another agent") end, "the message leaving")
    assert render(view) =~ "first thing"
    shows(view, "Rewound")

    # The next start is a fork of the session, cut after Claude's first reply.
    rewound = Agents.get(agent.id)
    assert rewound.resume_at =~ ~r/^uu_\d+_1$/

    say(view, "carry on")
    shows(view, "session fork-of-#{rewound.session_id}-at-#{rewound.resume_at}")

    # Claude is told, with that message, that the conversation was rewound.
    shows(view, "Told the agent about the rewind")

    # Once the fork has started it is the session, resumed from its end.
    eventually(fn -> Agents.get(agent.id).resume_at == nil end, "the fork taking over")
    assert Agents.get(agent.id).session_id =~ "fork-of-"
  end

  test "a rewind while Claude is working stops it, in one step", %{conn: conn} = ctx do
    {agent, view, _html} = open_agent(conn, ctx)
    say(view, "first thing")
    shows(view, "turn 1")
    say(view, "slow build")
    eventually(fn -> Agents.status(Agents.get(agent.id)).phase == :working end, "working")
    shows(view, "A long build")

    slow =
      Agents.view(agent.id).items
      |> Enum.find(&(&1.kind == :user and &1.text == "slow build"))

    eventually(fn -> has_element?(view, ~s|#items button[data-rewind="#{slow.n}"]|) end, "its ↶")
    view |> element(~s|#items button[data-rewind="#{slow.n}"]|) |> render_click()
    assert has_element?(view, "#rewind-here button", "Stop and rewind")

    view
    |> element(~s|button[data-rewind-confirm="#{slow.n}"]|, "Stop and rewind")
    |> render_click()

    eventually(fn -> not (render(view) =~ "slow build") end, "the message leaving")

    eventually(
      fn -> Agents.status(Agents.get(agent.id)).phase not in [:working, :stopping] end,
      "stopped"
    )

    assert is_binary(Agents.get(agent.id).rewind_note)
  end

  test "an agent that does not exist sends you back to the list", %{conn: conn} do
    assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, "/agents/nosuchagent")
    assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, "/agents/..%2F..")
  end

  test "a member sees the machines, and adding, setting up again and removing are an owner's",
       ctx do
    member = Loopyard.TestSession.conn(build_conn(), "Ana", "member")
    {:ok, list, html} = live(get(member, "https://www.example.com:4040/machines"))
    refute html =~ ~s(href="/machines/new")
    assert list |> element("#machines-owner-only") |> render() =~ "Only an owner"

    {:ok, adding, html} = live(get(member, "https://www.example.com:4040/machines/new"))
    refute has_element?(adding, "#join-line")
    refute html =~ "/machines/join/"
    assert html =~ "Only an owner"

    # Asked for anyway: no code made.
    render_hook(adding, "another", %{})
    refute render(adding) =~ "/machines/join/"
    refute has_element?(adding, "#join-line")

    {:ok, page, html} =
      live(get(member, "https://www.example.com:4040/machines/#{ctx.machine.id}/settings"))

    refute html =~ "Make a new join line"
    refute html =~ "Remove machine"
    # Renaming is anyone's, as for accounts and agents.
    assert has_element?(page, "#rename-machine")

    render_hook(page, "rejoin", %{"id" => ctx.machine.id})
    refute render(page) =~ "/machines/join/"
    render_hook(page, "remove", %{"id" => ctx.machine.id})
    assert Machines.get(ctx.machine.id)
    assert Machines.attached?(ctx.machine.id)

    # A machine asking: a member sees it waiting for an owner, named, and
    # cannot allow it or turn it away.
    key = machine_key()
    {:ok, request} = Machines.ask(Machines.invite(), "Asking Mac", key.certificate)
    track_request(request)

    for path <- ["/machines", "/machines/asking"] do
      {:ok, view, html} = live(get(member, "https://www.example.com:4040" <> path))
      assert html =~ "Asking Mac" or render(view) =~ "Asking Mac"
      assert render(view) =~ "Waiting for an owner to allow it."
      refute has_element?(view, "#asking-0-allow")
      Process.sleep(120)
      render_hook(view, "allow", %{"code" => request.id})
      render_hook(view, "deny", %{"code" => request.id})
    end

    assert Machines.request(request.id)
    refute Machines.by_key(LoopyardRunner.MachineKey.pin(key))

    assert {:error, _} =
             Machines.allow(request.id, elem(Loopyard.TestSession.device("Ana", "member"), 0))

    assert {:error, _} =
             Machines.refuse(request.id, elem(Loopyard.TestSession.device("Ana", "member"), 0))

    :ok = Machines.refuse(request.id, owner())
  end

  # A failed assertion must not leave an unanswered card in the next
  # owner's test. Only clean up the request this test created.
  defp track_request(request) do
    on_exit(fn ->
      if Machines.request(request.id), do: Machines.refuse(request.id, owner())
    end)
  end

  defp allow_machine(view, id) do
    selector = ~s|#asking-0-allow[phx-value-code="#{id}"]:not([disabled])|
    eventually(fn -> has_element?(view, selector) end, "Allow ready for this machine")
    view |> element(selector) |> render_click()
  end

  test "a machine asking is said in every owner's column, and allowed from where it leads", %{
    conn: conn
  } do
    {:ok, page, _html} = live(conn, "/ports")
    rail = find_live_child(page, "rail")
    refute render(rail) =~ "Asking to join"

    key = machine_key()
    {:ok, request} = Machines.ask(Machines.invite(), "Garage Mac", key.certificate)
    track_request(request)
    tail = Loopyard.Pin.tail(LoopyardRunner.MachineKey.pin(key))

    eventually(fn ->
      has_element?(rail, "a#rail-asking-#{request.id}[href='/machines/asking']")
    end)

    assert render(rail) =~ "Garage Mac"
    assert render(rail) =~ tail

    # Not in a member's: they cannot allow it.
    member = Loopyard.TestSession.conn(build_conn(), "Ana", "member")
    {:ok, theirs, _html} = live(member, "/ports")
    refute render(find_live_child(theirs, "rail")) =~ "Garage Mac"

    {:ok, asking, _html} = live(conn, "/machines/asking")
    assert has_element?(asking, "#asking-0", "Garage Mac")
    allow_machine(asking, request.id)
    machine = Machines.by_key(LoopyardRunner.MachineKey.pin(key))
    on_exit(fn -> Machines.remove(machine.id) end)
    assert has_element?(asking, "#start-on-joined[href='/agents/new?machine=#{machine.id}']")
    eventually(fn -> not has_element?(rail, "#rail-asking-#{request.id}") end)

    # Started from there, the new agent is on that machine.
    {:ok, form, _html} = live(conn, "/agents/new?machine=#{machine.id}")
    assert has_element?(form, ~s(input[name="agent[machine_id]"][value="#{machine.id}"][checked]))
  end

  test "Home has the places' tabs over it, its own in force", %{conn: conn} do
    for path <- ["/", "/home"] do
      {:ok, home, _html} = live(conn, path)
      assert has_element?(home, ~s|nav[aria-label="Home"] a[aria-current="page"]|, "Home")
      assert has_element?(home, ~s|nav[aria-label="Home"] a[href="/software"]|)
      # A new agent is made from the column beside it.
      refute has_element?(home, "#place-add")
    end
  end

  test "a machine asking is said over Home and the places on a phone, as a device is", %{
    conn: conn
  } do
    {:ok, home, _html} = live(conn, "/home")
    line = find_live_child(home, "asking-line-live")
    refute has_element?(line, "#asking-line")

    key = machine_key()
    {:ok, request} = Machines.ask(Machines.invite(), "Attic Mac", key.certificate)
    on_exit(fn -> Machines.refuse(request.id, owner()) end)

    # The column's own row, on Home, leading where the column's does; drawn
    # only where the column is not beside the page.
    eventually(fn ->
      has_element?(line, "a#line-asking-#{request.id}[href='/machines/asking']", "Attic Mac")
    end)

    assert render(home) =~ ~s(class="md:hidden")

    for path <- ["/accounts", "/ports", "/people"] do
      {:ok, view, _html} = live(conn, path)
      assert has_element?(find_live_child(view, "asking-line-live"), "#line-asking-#{request.id}")
    end

    # On Machines the request is the page's own card, so not said twice.
    {:ok, machines, _html} = live(conn, "/machines")

    refute has_element?(
             find_live_child(machines, "asking-line-live"),
             "#line-asking-#{request.id}"
           )

    assert has_element?(machines, "#asking-0", "Attic Mac")

    # Not over a sheet, nor over the agents where the column is the page.
    {:ok, form, _html} = live(conn, "/agents/new")
    refute find_live_child(form, "asking-line-live")

    # A member is not asked.
    member = Loopyard.TestSession.conn(build_conn(), "Ana", "member")
    {:ok, theirs, _html} = live(member, "/home")
    refute has_element?(find_live_child(theirs, "asking-line-live"), "#line-asking-#{request.id}")
  end

  test "this Loopyard has one name: Home, the column, Add a machine and Terminal", %{conn: conn} do
    name = Loopyard.name()
    assert name == Loopyard.Machines.local().name
    {:ok, home, html} = live(conn, "/home")
    assert html =~ name
    assert page_title(home) =~ name
    assert render(find_live_child(home, "rail")) =~ name
    refute render(find_live_child(home, "rail")) =~ ">Loopyard<"

    {:ok, _adding, html} = live(get(conn, "https://www.example.com:4040/machines/new"))
    assert html =~ "runs agents for #{name}"

    # Given a name of its own, it is that name everywhere.
    Loopyard.Settings.put("loopyard_name", "Studio")
    on_exit(fn -> Loopyard.Settings.put("loopyard_name", nil) end)
    assert Loopyard.name() == "Studio"
    {:ok, home, _html} = live(conn, "/home")
    assert page_title(home) =~ "Studio"
    {:ok, _adding, html} = live(get(conn, "https://www.example.com:4040/machines/new"))
    assert html =~ "runs agents for Studio"
  end

  test "a machine just allowed opens the new-agent form on it, at its folder", %{conn: conn} do
    {machine, _link} = joined("fresh-#{System.unique_integer([:positive])}")
    on_exit(fn -> Machines.remove(machine.id) end)

    # Its runner has not said its folders yet: its home, ready to type in.
    {:ok, form, _html} = live(conn, "/agents/new?machine=#{machine.id}")
    assert has_element?(form, ~s(input[name="agent[machine_id]"][value="#{machine.id}"][checked]))
    assert has_element?(form, ~s(input[name="agent[folder]"][value="~/"][data-take]))
    # Each choice says, under its name, how it is linked (two of one name
    # are told apart by it), not its folders.
    choice = form |> element("#new-machine-#{machine.id}") |> render()
    assert choice =~ machine.name
    assert choice =~ ~r/Direct|Through the relay|This machine|Offline/
    note = form |> element("#far-note") |> render()
    assert note =~ "Type its path on #{machine.name}: the project must already be there."
    refute note =~ "copied"

    # Opened plainly, the box is not taken.
    {:ok, plain, _html} = live(conn, "/agents/new")
    refute has_element?(plain, ~s(input[name="agent[folder]"][data-take]))
  end

  test "a machine removed from its page is said at the top of the list it lands on", %{
    conn: conn
  } do
    {machine, _link} = joined("gone-#{System.unique_integer([:positive])}")
    {:ok, page, _html} = live(conn, "/machines/#{machine.id}/settings")

    # A new page, opened at its top, where the notice is.
    {:ok, list, html} =
      page
      |> element("button", "Remove machine")
      |> render_click()
      |> follow_redirect(conn, "/machines")

    assert html =~ ~s(role="status")
    assert list |> element("[role=status]") |> render() =~ "#{machine.name} was removed."
    refute Machines.get(machine.id)
  end

  test "Remove machine cuts off a machine that has agents, and archives them",
       %{conn: conn} = ctx do
    {:ok, account} =
      Loopyard.Accounts.add(
        "kick-#{System.unique_integer([:positive])}",
        "sk-ant-tok-k-" <> String.duplicate("x", 40)
      )

    {:ok, agent} =
      Agents.create(%{
        "folder" => System.tmp_dir!(),
        "machine_id" => ctx.machine.id,
        "account_id" => account.id
      })

    on_exit(fn -> Agents.archive(agent.id) end)

    {:ok, page, html} = live(conn, "/machines/#{ctx.machine.id}/settings")
    assert html =~ "It is cut off at once. Its agent is stopped and archived."

    {:ok, _list, html} =
      page
      |> element("button", "Remove machine")
      |> render_click()
      |> follow_redirect(conn, "/machines")

    assert html =~ "#{ctx.machine.name} was removed."
    refute html =~ "Agents still live"
    refute Machines.get(ctx.machine.id)
    refute Machines.attached?(ctx.machine.id)
    assert %{archived: true} = Agents.get(agent.id)
    refute Enum.any?(Agents.list(), &(&1.id == agent.id))
  end

  test "Add a machine shows one command per owner: reloaded, in two tabs, reconnected", %{
    conn: conn
  } do
    at = "https://www.example.com:4040/machines/new"
    {:ok, view, html} = live(get(conn, at))
    # There as the page opens: nothing to tap first.
    code = line_code(html)
    assert line_code(render(view)) == code
    assert {:ok, nil} = Machines.invitation(code)

    # Reloaded, a second tab, the same page after a reconnect: the same
    # command, and the one shown first still works.
    {:ok, again, _html} = live(get(conn, at))
    {:ok, other, _html} = live(get(conn, at))
    assert line_code(render(again)) == code
    assert line_code(render(other)) == code
    assert {:ok, nil} = Machines.invitation(code)

    # Another owner has a command of their own.
    second = Loopyard.TestSession.conn(build_conn(), "Second owner", "owner")
    {:ok, theirs, _html} = live(get(second, at))
    refute line_code(render(theirs)) == code

    # Run on a Mac: the page opened again is at Allow, with that request.
    key = machine_key()
    {:ok, request} = Machines.ask(code, "Reopened Mac", key.certificate)
    track_request(request)
    {:ok, reopened, html} = live(get(conn, at))
    refute html =~ "/machines/join/#{code}"
    eventually(fn -> has_element?(reopened, "#asking-0", "Reopened Mac") end, "its card")

    # Answered, the next opening is a new command; the old one stays spent.
    :ok = Machines.refuse(request.id, owner())
    {:ok, fresh, _html} = live(get(conn, at))
    next = line_code(render(fresh))
    refute next == code
    assert Machines.invitation(code) == :error
    assert {:ok, nil} = Machines.invitation(next)
  end

  test "a command that runs out with Add a machine open is replaced by itself", %{conn: conn} do
    {:ok, view, html} = live(get(conn, "https://www.example.com:4040/machines/new"))
    code = line_code(html)
    # As if its hour were up.
    Loopyard.Links.cancel(code)
    send(view.pid, :ran_out)
    next = line_code(render(view))
    refute next == code
    assert {:ok, nil} = Machines.invitation(next)
  end

  defp line_code(html) do
    [_, code] = Regex.run(~r"/machines/join/([\w-]{40,})", html)
    code
  end

  test "the join script is one function called on its last line: cut short, it runs nothing", %{
    conn: conn
  } do
    code = Machines.invite()
    script = conn |> get("https://www.example.com:4040/machines/join/#{code}") |> response(200)
    assert script |> String.trim_trailing() |> String.ends_with?(~s(\njoin_machine "$@"))

    home = Path.join(System.tmp_dir!(), "join-home-#{System.unique_integer([:positive])}")
    File.mkdir_p!(home)
    on_exit(fn -> File.rm_rf(home) end)
    [head, _rest] = String.split(script, ~s(mkdir -p "$dir"\n), parts: 2)
    file = Path.join(home, "cut.sh")
    File.write!(file, head <> ~s(mkdir -p "$dir"\n))

    {_out, status} = System.cmd("sh", [file], env: [{"HOME", home}], stderr_to_stdout: true)
    refute status == 0
    refute File.exists?(Path.join(home, ".local"))
  end

  test "a hostile Host is only ever text in the join script", %{conn: conn} do
    code = Machines.invite()
    host = "evil'$(touch pwned)`id`;x.example"

    script =
      conn
      |> Map.merge(%{host: host, port: 4040})
      |> Plug.Adapters.Test.Conn.conn(:get, "/machines/join/#{code}", nil)
      |> Map.merge(%{scheme: :https, host: host, port: 4040})
      |> LoopyardWeb.Endpoint.call([])
      |> response(200)

    file = Path.join(System.tmp_dir!(), "hostile-#{System.unique_integer([:positive])}.sh")
    on_exit(fn -> File.rm(file) end)
    [url_line] = Regex.run(~r/^\s*url=.*$/m, script)
    File.write!(file, url_line <> ~s(\nprintf %s "$url"\n))
    dir = Path.dirname(file)
    assert {"https://" <> rest, 0} = System.cmd("sh", [file], cd: dir)
    assert rest == host <> ":4040"
    refute File.exists?(Path.join(dir, "pwned"))
    assert {_, 0} = System.cmd("sh", ["-n", file])
  end

  test "Add a machine: the command is there, the Mac asks, and Allow lets it in", %{
    conn: conn
  } do
    {:ok, view, html} = live(get(conn, "https://www.example.com:4040/machines/new"))
    # Nothing to fill in, nothing to tap: the machine names itself, and the
    # command is there as the page opens.
    refute html =~ ~s(name="name")
    assert has_element?(view, "#join-line")

    # The address the page was opened at, held to this server's key; no
    # -f, so a refusal's words reach the person instead of a bare 404.
    pin = Regex.escape(Loopyard.ServerKey.pin())

    assert [_, code] =
             Regex.run(
               ~r"curl -sSLk --pinnedpubkey &#39;#{pin}&#39; https://www.example.com:4040/machines/join/([\w-]{40,}) \| bash",
               html
             )

    assert has_element?(view, "#join-line-copy[data-text]", "Copy")
    refute html =~ "join line"
    assert html =~ "works once, for an hour"
    assert html =~ "same Apple Account"

    # Fetched (the Mac it was pasted on, downloading): said at once.
    assert conn |> get("https://www.example.com:4040/machines/join/#{code}") |> response(200)
    eventually(fn -> has_element?(view, "#join-fetched") end, "the page saying it was fetched")

    # The runner asks with the code, its machine's name, model and macOS, and its key.
    name = "Mac mini #{System.unique_integer([:positive])}"
    key = machine_key()
    certificate = Base.encode64(key.certificate)

    params = %{
      "name" => name,
      "certificate" => certificate,
      "model" => "Mac mini",
      "system" => "macOS 27.3"
    }

    asked = post(build_conn(), "/machines/join/#{code}", params) |> response(200)
    assert asked =~ "asking\n"
    assert {:asking, request} = Machines.answer(code, LoopyardRunner.MachineKey.pin(key))
    track_request(request)
    # Asking is not being in: no machine, and its key opens nothing.
    refute Enum.find(Machines.list(), &(&1.machine.name == name))
    refute Machines.by_key(LoopyardRunner.MachineKey.pin(key))

    # The card arrives by itself, on step three, with what helps decide.
    tail = Loopyard.Pin.tail(LoopyardRunner.MachineKey.pin(key))
    eventually(fn -> has_element?(view, "#asking-0") end, "the request arriving")
    assert has_element?(view, ~s(#join-steps li[aria-current="step"]), "Allow it here")
    card = view |> element("#asking-0") |> render()
    assert card =~ "#{name} is asking to join #{Loopyard.name()}"
    # One line of facts, one quiet line for the key's end, and the two buttons.
    assert card =~ "Mac mini · macOS 27.3 · Direct, from 127.0.0.1 · asked just now"
    key_line = view |> element("#asking-0-key") |> render()

    assert key_line =~
             ~s(Its key ends <span class="literal">#{tail}</span>, as Terminal there shows.)

    assert key_line =~ "text-meta"
    refute card =~ "Does Terminal"
    refute card =~ ~s(role="img")
    assert card =~ "Not mine"

    # Allow, once the card has been there a moment.
    allow_machine(view, request.id)
    machine = Enum.find(Machines.list(), &(&1.machine.name == name)).machine
    on_exit(fn -> Machines.remove(machine.id) end)
    assert machine.key == LoopyardRunner.MachineKey.pin(key)

    # The page moves on: joined, what to do next, and the way to it.
    assert render(view) =~ "#{name} joined"
    assert has_element?(view, "#start-on-joined[href='/agents/new?machine=#{machine.id}']")
    assert has_element?(view, "#open-joined")

    # The runner hears it, by its code and key.
    allowed =
      post(build_conn(), "/machines/join/#{code}/wait", %{"key" => machine.key}) |> response(200)

    assert allowed == "allowed\n#{name}\n#{Loopyard.name()}\n"

    # The code is spent: the line says so, and another key gets nothing.
    gone = get(build_conn(), "https://www.example.com:4040/machines/join/#{code}")
    assert gone.status == 404
    assert gone.resp_body =~ "That command does not work any more"
    assert gone.resp_body =~ "exit 1"

    other = %{params | "certificate" => Base.encode64(machine_key().certificate)}
    assert post(build_conn(), "/machines/join/#{code}", other).status == 404

    {:ok, list, html} = live(conn, "/machines")
    assert html =~ name

    # Linked, it says how.
    facts = %{"address" => "10.0.1.31", "os" => "unix/darwin", "arch" => "aarch64-apple"}
    :ok = Machines.attach(machine.id, self(), facts, [], :direct)
    eventually(fn -> render(list) =~ "Direct, from 10.0.1.31" end, "the list saying how")
    # The line may take two; what kind of Mac it is, the least of it, is
    # left out on a phone.
    assert has_element?(list, "#machine-#{machine.id} .line-clamp-2", "Direct, from 10.0.1.31")
    assert has_element?(list, "#machine-#{machine.id} .max-md\\:hidden", "macOS · Apple silicon")
    :ok = Machines.attach(machine.id, self(), %{}, [], :relayed)
    eventually(fn -> render(list) =~ "Through the relay" end, "the list saying how")

    # It can be renamed on its page, which shows the end of its key too,
    # and starts an agent there.
    {:ok, page, _html} = live(conn, "/machines/#{machine.id}")
    assert page |> element("#machine-key") |> render() =~ "…#{tail}"
    {:ok, its_agents, _html} = live(conn, "/machines/#{machine.id}/agents")
    assert has_element?(its_agents, "#page-add[href='/agents/new?machine=#{machine.id}']")
    {:ok, page, _html} = live(conn, "/machines/#{machine.id}/settings")
    page |> form("#rename-machine", %{name: "Studio B"}) |> render_submit()
    assert Machines.get(machine.id).name == "Studio B"
    # Said beside the button, where the person is, and in the title.
    assert page |> element("#renamed") |> render() =~ "Renamed."
    assert page_title(page) =~ "Studio B"

    # A runner that came with another version's words is said to need updating.
    Machines.subscribe()
    # The stand-in runner (this test) is let go first: only one that is not
    # attached is shown as needing it.
    Machines.cut(:relayed)
    Machines.turned_away(machine.id, 1)
    assert_receive {:machines, :changed}, 1_000
    eventually(fn -> Enum.find(Machines.list(), &(&1.machine.id == machine.id)).outdated end)
    {:ok, _view, html} = live(conn, "/machines")
    assert html =~ "Needs updating"
  end

  test "Add a machine through the relay or on loopback says where a line can be had", %{
    conn: conn
  } do
    # Opened on this machine with no network address, there is nowhere to
    # join, and no command is made.
    {:ok, view, html} = live(conn, "/machines/new")
    assert html =~ "listening on this computer only"
    refute has_element?(view, "#join-line")

    # With remote access on, a line that works from anywhere: through the relay.
    :persistent_term.put({Loopyard.Remote, :origin}, "https://studio.relay.test")
    on_exit(fn -> :persistent_term.erase({Loopyard.Remote, :origin}) end)
    {:ok, view, _html} = live(conn, "/machines/new")
    assert render(view) =~ "https://studio.relay.test/machines/join/"

    # Opened through the relay, the same.
    {:ok, view, _html} = live(conn, "https://studio.relay.test/machines/new")
    assert render(view) =~ "https://studio.relay.test/machines/join/"
  end

  test "the join script fetched through the relay links through it, and directly when it can",
       %{conn: conn} do
    :persistent_term.put({Loopyard.Remote, :origin}, "https://studio.relay.test")
    :persistent_term.put({Loopyard.Remote, :host}, "studio.relay.test")

    on_exit(fn ->
      :persistent_term.erase({Loopyard.Remote, :origin})
      :persistent_term.erase({Loopyard.Remote, :host})
    end)

    code = Machines.invite()

    # The relay's name however the request wrote it (`Loopyard.Remote.relayed?/1`).
    script = conn |> get("https://Studio.Relay.TEST./machines/join/#{code}") |> response(200)
    assert script =~ "url='https://studio.relay.test'"
    refute script =~ "--link"

    # Through the relay: fetched there, and the runner told the relay.
    script = conn |> get("https://studio.relay.test/machines/join/#{code}") |> response(200)
    assert script =~ "url='https://studio.relay.test'"
    assert script =~ ~s(runner install --url "$url" --key "$key" --relay 'studio.relay.test:443')
    file = Path.join(System.tmp_dir!(), "join-#{System.unique_integer([:positive])}.sh")
    File.write!(file, script)
    on_exit(fn -> File.rm(file) end)
    assert {_, 0} = System.cmd("sh", ["-n", file], stderr_to_stdout: true)

    # On the server's network: directly first, the relay to fall back to.
    script = conn |> get("https://10.0.1.5:4040/machines/join/#{code}") |> response(200)
    assert script =~ "url='https://10.0.1.5:4040'"

    assert script =~
             "--link '10.0.1.5:#{Loopyard.RunnerLink.link_port()}' --relay 'studio.relay.test:443'"
  end

  test "a machine turned away through the relay says what would let it in", %{conn: conn} do
    {machine, _link} = joined("away-#{System.unique_integer([:positive])}")
    on_exit(fn -> Machines.remove(machine.id) end)
    Machines.subscribe()
    Machines.refused(machine.id, :needs_remote_access)
    assert_receive {:machines, :changed}, 1_000

    {:ok, list, html} = live(conn, "/machines")
    assert html =~ "Through the relay needs"
    assert has_element?(list, "#machine-#{machine.id} a[href='/remote/subscription']")

    {:ok, page, html} = live(conn, "/machines/#{machine.id}")
    assert html =~ "Needs remote access"
    assert html =~ "links directly, for free"
    assert has_element?(page, "a[href='/remote/subscription']", "remote access")

    # Once it is attached, the mark goes.
    :ok = Machines.attach(machine.id, self(), %{}, [], :direct)
    {:ok, _list, html} = live(conn, "/machines")
    refute html =~ "Through the relay needs"
  end

  test "a Mac that may not look at its screen says which app to allow", %{conn: conn} do
    {machine, _link} = joined("mac-#{System.unique_integer([:positive])}")
    on_exit(fn -> Machines.remove(machine.id) end)

    row = fn ->
      {:ok, _view, html} = live(conn, "/machines/#{machine.id}/settings")
      html
    end

    Machines.attach(machine.id, self(), %{"screen_capture" => true}, [], :direct)
    refute row.() =~ "Screen Recording"

    facts = %{"screen_capture" => false, "screen_capture_app" => "Terminal"}
    Machines.attach(machine.id, self(), facts, [], :direct)
    assert row.() =~ "allow Terminal under System Settings"
    # It is about the Mac's own screen only, and says what works without it.
    assert row.() =~ "headless browser"

    # A detached screen probe may only be able to identify itself.
    Machines.attach(
      machine.id,
      self(),
      %{facts | "screen_capture_app" => "osascript"},
      [],
      :direct
    )

    refute row.() =~ "Screen Recording"
  end

  # An agent whose record already holds `n` messages, opened.
  defp long_agent(conn, ctx, n) do
    agent = agent(ctx)
    file = Loopyard.Agents.Log.file(agent.id)
    File.mkdir_p!(Path.dirname(file))

    File.write!(
      file,
      for i <- 1..n do
        [Jason.encode!(%{"k" => "in", "n" => i, "t" => Loopyard.now(), "m" => message(i)}), ?\n]
      end
    )

    {:ok, view, _html} = live(conn, ~p"/agents/#{agent.id}")
    {agent, view}
  end

  defp message(i),
    do: %{
      "type" => "user",
      "message" => %{"role" => "user", "content" => [%{"type" => "text", "text" => "note #{i}."}]}
    }

  # The ids of what is on the page, top to bottom.
  defp on_page(view) do
    view
    |> element("#items")
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#items > [data-kind]")
    |> LazyHTML.attribute("id")
  end

  defp numbers(view),
    do: Enum.map(on_page(view), &(&1 |> String.trim_leading("i-u-") |> String.to_integer()))

  test "a message can still expand after newer steps fill the conversation window",
       %{conn: conn} = ctx do
    {agent, _} = long_agent(conn, ctx, 401)
    refute Enum.any?(items(agent.id, :user), &(&1.id == "u:1"))
    path = "/agents/#{agent.id}/items/u-1"
    assert response(get(conn, path <> "/raw"), 200) == "note 1."
    refute response(get(build_conn(), path <> "/raw"), 302) =~ "note 1."
  end

  test "a long conversation is a window on the page: a piece added at one end comes off the other",
       %{conn: conn} = ctx do
    {agent, view} = long_agent(conn, ctx, 300)
    assert numbers(view) == Enum.to_list(241..300)
    refute has_element?(view, "#later")

    # Opened at an item's own address, the page starts just before it.
    {:ok, at, _html} = live(conn, ~p"/agents/#{agent.id}?at=u-100")
    assert numbers(at) == Enum.to_list(97..156)
    assert has_element?(at, "#later", "144 later")

    # Back up the conversation the page never holds more than 120: once it
    # is full, what comes above goes from below, and the page says so.
    for _ <- 1..4 do
      view |> element("#earlier") |> render_click()
      assert length(on_page(view)) <= 120
    end

    assert numbers(view) == Enum.to_list(1..120)
    refute has_element?(view, "#earlier")
    assert has_element?(view, "#later", "180 later")

    # Back down, the same: what comes below goes from above.
    view |> element("#later") |> render_click()
    assert numbers(view) == Enum.to_list(61..180)
    assert has_element?(view, "#earlier", "60 earlier")
    assert has_element?(view, "#later", "120 later")

    view |> element("#later") |> render_click()
    view |> element("#later") |> render_click()
    assert numbers(view) == Enum.to_list(181..300)
    refute has_element?(view, "#later")
    assert has_element?(view, "#earlier", "180 earlier")
  end

  test "at the end the page follows what arrives and lets the oldest go; away from it, it holds it",
       %{conn: conn} = ctx do
    {agent, view} = long_agent(conn, ctx, 300)

    # At the end, new items join it, and the page stays within its window.
    arrived =
      for i <- 301..380,
          do: %{id: "u:#{i}", kind: :user, text: "note #{i}.", images: [], files: [], n: i}

    send(view.pid, {:agent_items, agent.id, arrived})
    assert numbers(view) == Enum.to_list(261..380)
    assert has_element?(view, "#earlier", "260 earlier")

    # Away from the end, what arrives is not drawn after the gap; it is held,
    # and counted below.
    {agent, view} = long_agent(conn, ctx, 300)
    view |> element("#earlier") |> render_click()
    view |> element("#earlier") |> render_click()
    assert numbers(view) == Enum.to_list(121..240)

    {:ok, other, _html} = live(conn, ~p"/agents/#{agent.id}")
    say(other, "said while away")
    shows(other, "echo: ")

    eventually(fn ->
      [_, n] = Regex.run(~r/(\d+) later/, render(view))
      String.to_integer(n) > 60
    end)

    refute has_element?(view, "#items", "said while away")
    assert numbers(view) == Enum.to_list(121..240)

    # The arrow to the latest draws the page again on the end.
    render_hook(view, "latest", %{})
    refute has_element?(view, "#later")
    assert has_element?(view, "#items", "said while away")
    assert has_element?(view, "#items", "echo: ")
    assert length(on_page(view)) <= 120

    # So does sending from a page that stops short of it.
    view |> element("#earlier") |> render_click()
    view |> element("#earlier") |> render_click()
    assert has_element?(view, "#later")
    say(view, "sent from back up")
    refute has_element?(view, "#later")
    shows(view, "sent from back up")
  end

  test "a watch link opens on the end of a long conversation, drawn as the agent's page draws it, and follows it",
       %{conn: conn} = ctx do
    {agent, owner} = long_agent(conn, ctx, 300)
    {:ok, token} = Loopyard.Agents.watch_link(agent.id)
    {:ok, watcher, html} = live(build_conn(), "/watch/" <> token)

    # Only the end, the same piece the agent's page opens on, not all 300.
    assert numbers(watcher) == Enum.to_list(241..300)
    assert numbers(watcher) == numbers(owner)
    refute html =~ "note 1."

    # The same parts on both: the conversation the Scroll hook follows, the
    # line that loads what is above, and the arrow back to the latest.
    for view <- [owner, watcher] do
      assert has_element?(
               view,
               "#conversation[phx-hook=Scroll] #earlier[data-earlier]",
               "240 earlier"
             )

      assert has_element?(view, "#conversation[phx-hook=Scroll] #items[phx-update=stream]")
      assert has_element?(view, ~s([data-bottom][aria-label="Go to the latest"]))
    end

    # Scrolled up, the piece before, and never more than the window.
    for _ <- 1..4, do: watcher |> element("#earlier") |> render_click()
    assert numbers(watcher) == Enum.to_list(1..120)
    assert has_element?(watcher, "#later", "180 later")

    # Away from the end, what arrives is held below; the arrow goes to it.
    say(owner, "said while scrolled up")

    eventually(fn ->
      [_, n] = Regex.run(~r/(\d+) later/, render(watcher))
      String.to_integer(n) > 180
    end)

    refute has_element?(watcher, "#items", "said while scrolled up")
    render_hook(watcher, "latest", %{})
    refute has_element?(watcher, "#later")
    assert has_element?(watcher, "#items", "said while scrolled up")

    # At the end, what arrives is drawn after it, live, as it comes.
    say(owner, "said at the end")
    eventually(fn -> has_element?(watcher, "#items", "said at the end") end)
    refute has_element?(watcher, "#later")
    assert length(on_page(watcher)) <= 120

    [last] =
      watcher
      |> element("#items")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#items > [data-kind]:last-child")
      |> Enum.map(&LazyHTML.text/1)

    assert last =~ "said at the end" or last =~ "echo: "

    # Reading is all a watcher's page answers: nothing that writes.
    socket = %Phoenix.LiveView.Socket{assigns: %{id: agent.id, __changed__: %{}}}

    for event <- ~w(send stop archive watch_link unwatch rename) do
      assert_raise FunctionClauseError, fn ->
        LoopyardWeb.WatchLive.handle_event(event, %{}, socket)
      end
    end
  end

  test "a watch link is given at the Loopyard Link when browsers can open it there",
       %{conn: conn} = ctx do
    agent = agent(ctx)
    {:ok, settings, _} = live(conn, "/agents/#{agent.id}/details?view=machine")

    on_exit(fn ->
      for key <- [:host, :browsers], do: :persistent_term.erase({Loopyard.Remote, key})
    end)

    made = fn ->
      render_click(settings, "watch_link")
      [url] = Regex.run(~r"https?://[^\"/]+/watch/[A-Za-z0-9_-]{43}", render(settings))
      url
    end

    # No link: the address the page was opened at.
    assert made.() =~ ~r"\Ahttp://www\.example\.com/watch/"

    # A link that browsers are not let in at yet is no address to give.
    :persistent_term.put({Loopyard.Remote, :host}, "home.relay.test")
    :persistent_term.put({Loopyard.Remote, :browsers}, false)
    assert made.() =~ ~r"\Ahttp://www\.example\.com/watch/"

    # With browsers carried there, the link works from any network.
    :persistent_term.put({Loopyard.Remote, :browsers}, true)
    url = made.()
    assert url =~ ~r"\Ahttps://home\.relay\.test/watch/"
    "/watch/" <> token = URI.parse(url).path
    assert Loopyard.Agents.watched(token).id == agent.id
  end

  test "two windows open on one agent both follow it", %{conn: conn} = ctx do
    {agent, first, _html} = open_agent(conn, ctx, %{"name" => "watched"})
    {:ok, second, _html} = live(conn, ~p"/agents/#{agent.id}")

    say(first, "typed in the first window")
    shows(second, "typed in the first window")
    shows(second, "echo: token sk-ant-tok-a-")
    # The tab of a window left open says what its agent is doing.
    eventually(fn -> page_title(second) =~ "watched · Ready" end, "the tab's title")
  end

  test "one person on two devices is one person" do
    alias LoopyardWeb.Presence
    {:ok, person} = Loopyard.People.create("Dev #{System.unique_integer([:positive])}", "member")
    me = self()

    other =
      spawn(fn ->
        Presence.here(person.id, nil)
        send(me, :there)
        Process.sleep(:infinity)
      end)

    assert_receive :there
    Presence.here(person.id, "a1")

    assert [%{name: name, agents: ["a1"]}] = Enum.filter(Presence.people(), &(&1.id == person.id))
    assert name == person.name

    Process.exit(other, :kill)
  end

  test "a chat opens alone in a window of its own, and works there as on the agent's page",
       %{conn: conn} = ctx do
    {agent, page, _html} = open_agent(conn, ctx, %{"name" => "torn"})

    {:ok, settings, _} = live(conn, "/agents/#{agent.id}/side?view=machine")

    assert has_element?(
             settings,
             ~s|a#chat-only[href="/agents/#{agent.id}/chat"][target="_blank"]|
           )

    ana = Loopyard.TestSession.conn(build_conn(), "Ana", "member")
    {:ok, chat, html} = live(ana, ~p"/agents/#{agent.id}/chat")
    assert html =~ "torn" and html =~ ~s(id="composer") and html =~ ~s(id="items")
    # The chat alone: no left column, no right column, a way back.
    refute has_element?(chat, "#people")
    refute has_element?(chat, "nav[aria-label=Agents]")
    refute has_element?(chat, "#side-ports")
    refute html =~ "rename-side"
    assert has_element?(chat, ~s|a[href="/agents/#{agent.id}"][aria-label="Open in Loopyard"]|)
    eventually(fn -> page_title(chat) =~ "torn · " end, "the tab's title")

    # Whoever has it open is here, looking at that agent.
    eventually(
      fn ->
        Enum.any?(LoopyardWeb.Presence.people(), &(&1.name == "Ana" and &1.agents == [agent.id]))
      end,
      "the viewer counted as on the agent"
    )

    assert has_element?(chat, "header #machine-open[href]")
    {:ok, settings, _} = live(ana, "/agents/#{agent.id}/details")

    # Kept as it is typed, so a sheet closed with the field still in focus
    # keeps the new name; emptied on the way, the old one stays.
    assert has_element?(settings, ~s(#title-rename-side input[name=name][phx-debounce="500"]))
    settings |> form("#title-rename-side", %{name: ""}) |> render_change()
    refute Agents.get(agent.id).name == ""
    settings |> form("#title-rename-side", %{name: "Typed over"}) |> render_change()
    eventually(fn -> Agents.get(agent.id).name == "Typed over" end, "the name kept as typed")

    say(chat, "sent from the window")
    shows(chat, "sent from the window")
    shows(page, "sent from the window")
  end

  test "a background command has a page of its own, linked from the agent, that follows it",
       %{conn: conn} = ctx do
    {agent, view, _html} = open_agent(conn, ctx, %{"name" => "builder"})
    say(view, "bg please")
    shows(view, "it runs in the background")

    # A background command is a process on the machine, not the model's
    # work: it is listed in the machine view, not the model's, each a link.
    eventually(
      fn -> has_element?(view, ~s(#items a[href*="/tasks/tool_"])) end,
      "the command in the conversation"
    )

    refute has_element?(view, "[data-going-group]", "Background commands")
    render_click(view, "inspect", %{"view" => "machine"})
    eventually(fn -> has_element?(view, "a[data-going]") end, "the list of what is going on")
    # Under it, whose it is: the agent's own here, not a sub-agent's.
    assert has_element?(view, "a[data-going]", "By builder")
    [path] = Regex.run(~r"/agents/#{agent.id}/tasks/tool_[A-Za-z0-9_]+", render(view))

    {:ok, task, html} = live(conn, path)
    assert html =~ "builder · background command"
    # A page of its own, with no column beside it: from the agent's list
    # and from the conversation alike it opens in a window of its own (the
    # app's window, a sheet on a phone; a browser's tab), with the same sign.
    refute has_element?(task, "[data-shell-sidebar]")
    assert has_element?(task, ~s|a[data-shell-item="back"][href="/agents/#{agent.id}"]|)

    assert has_element?(
             view,
             ~s|a[data-going][href="#{path}"][data-shell="window"][target="_blank"] svg|
           )

    assert has_element?(view, ~s|#items a[href="#{path}"][data-shell="window"]|)
    refute has_element?(view, ~s|a[data-going] [aria-hidden]|, "›")
    # Under a heading in the column's label voice, rows like any group's.
    assert has_element?(view, "[data-going-group] h2", "Background commands")
    # Its title is the agent switcher too, as the agent's name is.
    refute has_element?(task, "a#switch")
    # Nothing is folded: there is no choice to make.
    refute has_element?(task, "#open-steps")
    # The command and what it prints are one block, as a terminal shows them,
    # last on the page, which keeps to its end.
    assert has_element?(task, ~s([data-book="terminal"]), "$ sleep 600")
    assert has_element?(task, ~s(#conversation[phx-hook="Scroll"]))
    assert has_element?(task, ".to-latest button[data-bottom]")

    # In the app it is a sheet on a phone, which its page declares, with
    # nothing beside it.
    app =
      build_conn()
      |> Loopyard.TestSession.conn()
      |> put_req_header("user-agent", "Mozilla/5.0 LoopyardShell/25")

    {:ok, in_app, _html} = live(app, path)
    assert has_element?(in_app, ~s|[data-shell-present="sheet"]|)
    refute has_element?(in_app, "[data-shell-sidebar]")
    refute has_element?(in_app, ~s|[data-shell-item="back"]|)
    assert page_title(task) =~ "sleep 600 · Running"

    # What the command prints is read from its machine while the page is open.
    eventually(
      fn -> render(task) =~ "first line from the background" end,
      "the command's output on its page"
    )

    # Stopping the agent's process ends what ran inside it, and the page says so.
    :ok = Loopyard.Agents.stop(agent.id)

    eventually(
      fn -> page_title(task) =~ "sleep 600 · Stopped" end,
      "the task's page saying it stopped"
    )

    eventually(fn -> not has_element?(view, "a[data-going]") end, "nothing going on any more")
  end

  test "Claude stops the selected local child without interrupting the parent",
       %{conn: conn} = ctx do
    {agent, view, _} = open_agent(conn, ctx, %{"name" => "Child"})
    say(view, "sub please")
    eventually(fn -> has_element?(view, "a[data-going]") end)
    [%{tool: key}] = Loopyard.Agents.summary(agent.id).going
    {:ok, task, _} = live(conn, "/agents/#{agent.id}/tasks/#{key}")
    assert has_element?(task, "[phx-click=stop_task]")
    {:ok, token} = Loopyard.Agents.watch_link(agent.id)
    {:ok, viewer, _} = live(conn, "/watch/#{token}/tasks/#{key}")
    refute has_element?(viewer, "[phx-click=stop_task]")
    # A link ended by its owner stops the viewer's page on the server: it is
    # never only asked to leave, or it would go on being sent the work.
    [%{"id" => link}] = Loopyard.Agents.get(agent.id).watch
    Loopyard.Agents.unwatch(agent.id, link)
    assert_redirect(viewer, "/watch/#{token}")
    generation = Loopyard.Agents.summary(agent.id).session.token
    task |> element("[phx-click=stop_task]") |> render_click()
    eventually(fn -> render(task) =~ "Stopped" end)
    refute has_element?(task, "[phx-click=stop_task]")
    assert %{phase: :working, agents: 0} = Loopyard.Agents.summary(agent.id).status
    assert {:error, _} = Loopyard.Agents.stop_task(agent.id, key, generation)
  end

  test "a sub-agent started in the middle of a turn is listed on a page already open",
       %{conn: conn} = ctx do
    {agent, view, _html} = open_agent(conn, ctx, %{"name" => "scout"})
    say(view, "sub please")

    # The agent was already working when the sub-agent started: what is going
    # on changes while its state does not.
    eventually(
      fn -> has_element?(view, ~s|a[data-going][href^="/agents/#{agent.id}/tasks/tool_"]|) end,
      "the sub-agent among what is going on"
    )

    # All of them, drawn: this one hangs from the agent, at work now.
    assert has_element?(view, ~s|a[href="/agents/#{agent.id}/sub-agents"]|, "All sub-agents")
    {:ok, graph, _html} = live(conn, ~p"/agents/#{agent.id}/sub-agents")
    row = ~s|[data-family] li[data-depth="0"] a[href^="/agents/#{agent.id}/tasks/tool_"]|
    assert has_element?(graph, row, "Look around")
    assert has_element?(graph, "[data-run=running].activity-now")

    :ok = Loopyard.Agents.stop(agent.id)
    eventually(fn -> not has_element?(view, "a[data-going]") end, "nothing going on any more")

    # Over, it is still listed, and still in the graph, which nobody reloaded.
    assert has_element?(view, "#sub-agents-side a", "Look around")
    eventually(fn -> has_element?(graph, "[data-run=stopped]") end, "stopped in the graph")
    refute has_element?(graph, ".activity-now")
  end

  test "an agent that has used no sub-agents says so, in its column and on their page",
       %{conn: conn} = ctx do
    {agent, view, _html} = open_agent(conn, ctx, %{"name" => "alone"})
    assert has_element?(view, "#sub-agents-side", "None yet")
    refute has_element?(view, "#sub-agents-side a")
    {:ok, page, _html} = live(conn, ~p"/agents/#{agent.id}/sub-agents")
    assert has_element?(page, "[data-empty]", "No sub-agents yet")
  end

  test "a turn over with a command still going is still at work: the turn bar says so and moves",
       %{conn: conn} = ctx do
    {agent, view, _html} = open_agent(conn, ctx, %{"name" => "bg"})
    say(view, "bg please")
    shows(view, "it runs in the background")

    eventually(
      fn -> Agents.status(Agents.get(agent.id)).phase == :ready end,
      "the turn over"
    )

    eventually(
      fn -> has_element?(view, "#working", "Working in the background") end,
      "the turn bar saying it works on"
    )

    assert has_element?(view, "#working [data-working-beside]", "1 command")
    assert has_element?(view, "#working .activity-now")
    refute has_element?(view, "#working", "Ready")

    :ok = Loopyard.Agents.stop(agent.id)
    eventually(fn -> not has_element?(view, "#working .activity-now") end, "still once it ends")
  end

  test "a watch link shows an agent and its tasks live, has nothing that writes, and can be ended",
       %{conn: conn} = ctx do
    {agent, owner, _html} = open_agent(conn, ctx, %{"name" => "shared"})
    say(owner, "bg please")
    shows(owner, "it runs in the background")

    # The owner makes a link in the agent's panel. It is shown once.
    {:ok, settings, _} = live(conn, "/agents/#{agent.id}/details?view=machine")
    render_click(settings, "watch_link")
    [url] = Regex.run(~r"http://[^\"]+/watch/[A-Za-z0-9_-]{43}", render(settings))
    path = URI.parse(url).path
    "/watch/" <> token = path
    refute File.read!(Loopyard.Store.file(Loopyard.Agent, agent.id)) =~ token

    # Someone with the link follows along: the conversation, live.
    {:ok, watcher, html} = live(conn, path)
    assert html =~ "it runs in the background"
    assert html =~ "Watching"
    refute html =~ ~s(id="composer")
    refute html =~ "Agent settings"
    say(owner, "typed by the owner")
    shows(watcher, "typed by the owner")

    # Nothing on a watcher's pages writes: a task's has no event to answer,
    # and the agent's only its scrolling (see the long-conversation test).
    Code.ensure_loaded!(LoopyardWeb.TaskLive)
    refute function_exported?(LoopyardWeb.TaskLive, :handle_event, 3)

    # Its tasks have pages under the same link, with their output.
    [task_path] = Regex.run(~r"#{path}/tasks/tool_[A-Za-z0-9_]+", render(watcher))
    {:ok, task, _task_html} = live(conn, task_path)
    assert has_element?(task, ~s([data-book="terminal"]), "$ sleep 600")
    eventually(fn -> render(task) =~ "first line from the background" end, "the output")

    # The owner's addresses are not reachable through the token.
    assert Loopyard.Agents.watched(token).id == agent.id
    assert Loopyard.Agents.watched(String.reverse(token)) == nil
    assert Loopyard.Agents.watched("nope") == nil

    # Ending the link turns away whoever has it open, on both pages.
    [%{"id" => link_id}] = Loopyard.Agents.get(agent.id).watch
    render_click(settings, "unwatch", %{"id" => link_id})
    assert_redirect(watcher, path)
    assert_redirect(task, path)
    {:ok, _dead, dead_html} = live(conn, path)
    assert dead_html =~ "This watch link does not work"
    assert get(conn, path <> "/artifacts/" <> String.duplicate("a", 64)).status == 404
  end

  test "a watch link opens for someone who is not signed in, and only what it is for", ctx do
    agent = agent(ctx, %{"name" => "behind"})
    {:ok, token} = Loopyard.Agents.watch_link(agent.id)
    conn = build_conn()

    assert redirected_to(get(conn, ~p"/agents/#{agent.id}")) == "/welcome"
    assert redirected_to(get(conn, ~p"/inference")) == "/welcome"
    assert html_response(get(conn, "/watch/" <> token), 200) =~ "behind"
  end

  test "a task that is not there sends you back to its agent", %{conn: conn} = ctx do
    agent = agent(ctx)

    assert {:error, {:live_redirect, %{to: to}}} = live(conn, ~p"/agents/#{agent.id}/tasks/nope")
    assert to == ~p"/agents/#{agent.id}"
    assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, "/agents/nope/tasks/nope")
  end

  test "Stop waits for the turn to end and offers recovery if ignored", %{conn: conn} = ctx do
    {agent, chat, _} = open_agent(conn, ctx)
    say(chat, "slow ignore once")
    shows(chat, "A long build")
    stop = "#working button[aria-label=Stop]"
    chat |> element(stop) |> render_click()
    shows(chat, "Stopping…")
    assert has_element?(chat, stop <> "[disabled]")
    [{pid, _}] = Registry.lookup(Loopyard.Agents.Registry, agent.id)
    timer = :sys.get_state(pid).interrupt
    assert is_reference(timer)
    :ok = Agents.interrupt(agent.id)
    assert :sys.get_state(pid).interrupt == timer
    send(pid, {:timeout, timer, :interrupt})
    shows(chat, "Still working")
    assert has_element?(chat, "#working a[href='/agents/#{agent.id}/process']")
    chat |> element(stop <> ":not([disabled])") |> render_click()
    eventually(fn -> Agents.status(agent).phase == :ready end, "the retry closing the turn")
    refute has_element?(chat, "#working-now")
  end

  test "the fleet page follows an agent: its status, its process, what it spent",
       %{conn: conn} = ctx do
    agent = agent(ctx, %{"name" => "watched"})
    {:ok, fleet, html} = live(conn, "/activity")
    row = fn -> fleet |> element("#fleet-agent-#{agent.id}") |> render() end

    # Every row opens the thing it is about at that thing's own address.
    assert html =~ ~s(href="/agents/#{agent.id}")
    assert row.() =~ "Idle"
    assert row.() =~ "Not running"
    assert row.() =~ ctx.a.name

    {:ok, chat, _html} = live(conn, ~p"/agents/#{agent.id}")
    say(chat, "slow build")
    eventually(fn -> row.() =~ "Working" end, "the fleet page saying it is working")
    eventually(fn -> page_title(fleet) =~ "working" end, "the fleet tab's title")

    render_click(chat, "interrupt")
    say(chat, "hello")
    eventually(fn -> row.() =~ "$0.01" end, "the fleet page showing what was spent")
    assert row.() =~ "fake-model"

    now = System.system_time(:second)

    proc = %{
      "id" => Agents.proc_id(Agents.get(agent.id)),
      "os_pid" => 4242,
      "exited" => false,
      "started_at" => now - 600,
      "last_output_at" => now,
      "children" => 1,
      "rss_kb" => 204_800
    }

    # An older runner: the process alone, no tree, no machine memory.
    Machines.vitals(ctx.machine.id, %{"load" => [2.0], "procs" => [proc]})
    eventually(fn -> row.() =~ "200 MB" end, "the process report")
    assert row.() =~ "Up 10 min"
    assert row.() =~ "1 child process"

    # The row opens the agent, its process, its account and its machine.
    for to <- [
          "/agents/#{agent.id}",
          "/agents/#{agent.id}/process",
          "/accounts/#{ctx.a.id}",
          "/machines/#{ctx.machine.id}"
        ] do
      assert has_element?(fleet, ~s|#fleet-agent-#{agent.id} a[href="#{to}"]|)
    end

    # The account and the machine are told apart by their columns, each
    # under its heading; no box around the row.
    assert has_element?(fleet, "ul.listing li.listing-head", "Account")
    assert has_element?(fleet, "ul.listing li.listing-head", "Machine")
    assert has_element?(fleet, "ul.listing > li#fleet-agent-#{agent.id}")

    # Only the agents: the accounts and machines have pages of their own.
    refute has_element?(fleet, "#fleet-account-#{ctx.a.id}")
    refute has_element?(fleet, "#fleet-machine-#{ctx.machine.id}")

    # A newer runner counts the whole tree and the machine's memory.
    tree = Map.merge(proc, %{"tree_rss_kb" => 409_600, "tree_procs" => 3, "tree_cpu" => 12.0})

    Machines.vitals(ctx.machine.id, %{
      "load" => [2.0],
      "procs" => [tree],
      "mem_total_kb" => 16_777_216,
      "mem_used_kb" => 8_388_608,
      "runner_memory" => 52_428_800
    })

    eventually(fn -> row.() =~ "400 MB" end, "the tree's memory")
    assert row.() =~ "12% CPU"

    # The machine's page: its memory over the half hour, and what is using
    # it, each agent linked to its process.
    {:ok, page, _html} = live(conn, "/machines/#{ctx.machine.id}/memory")
    memory = page |> element("#machine-memory") |> render()
    assert memory =~ "8.0 GB"
    assert memory =~ "of 16 GB"
    users = page |> element("#users-memory") |> render()
    assert users =~ "watched"
    assert users =~ "400 MB"
    assert users =~ "3 processes"
    assert has_element?(page, ~s|#users-memory a[href="/agents/#{agent.id}/process"]|)
    {:ok, its_agents, _html} = live(conn, "/machines/#{ctx.machine.id}/agents")
    assert has_element?(its_agents, "#fleet-agent-#{agent.id}", ctx.a.name)
    {:ok, page, _html} = live(conn, "/machines/#{ctx.machine.id}")
    assert page |> element("#machine-portrait") |> render() =~ "3 processes under them"
    {:ok, _settings, html} = live(conn, "/machines/#{ctx.machine.id}/settings")
    assert html =~ "50 MB, Loopyard&#39;s own process"

    # The account's page lists its agents with what each spent.
    {:ok, account, _html} = live(conn, "/accounts/#{ctx.a.id}/agents")
    agents = account |> element("#fleet-agent-#{agent.id}") |> render()
    assert agents =~ "$0.01"
    assert agents =~ ctx.machine.name

    # Beside the agent: under Inference, the account it is on, a row like
    # Model and Effort whose menu moves it to another account.
    {:ok, beside, html} = live(conn, "/agents/#{agent.id}")
    # Inference is the column's first view: the model matters most.

    assert has_element?(
             beside,
             ~s|#inference-side button#inference-side-account[popovertarget="inference-side-pop"]|
           )

    # Model and effort are two rows, each with a plain menu of its own,
    # chosen in place.
    assert has_element?(beside, ~s|#inference-side [popovertarget="model-side-pop"]|)
    assert has_element?(beside, "#model-side-pop [role=menuitemradio]")
    refute has_element?(beside, "#model-side-pop [data-model-grid]")

    {:ok, sheet, _html} = live(conn, "/agents/#{agent.id}/account")

    for account <- Accounts.list() do
      assert has_element?(sheet, ~s|[data-account-choice="#{account.id}"]|)
    end

    assert has_element?(
             sheet,
             ~s|[data-account-choice="#{agent.account_id}"][aria-checked=true][disabled]|
           )

    refute html =~ "Running as"
  end

  test "account limits stay in Inference without a recommendation below Home's cards",
       %{conn: conn} = ctx do
    agent(ctx)

    limit = %{
      "status" => "rejected",
      "resetsAt" => System.system_time(:second) + 7_000,
      "unifiedWindows" => %{"seven_day" => %{"utilization" => 1.0}}
    }

    Accounts.observe(ctx.a.id, limit)
    {:ok, home, _html} = live(conn, "/home")
    assert has_element?(home, ~s|#card-inference[href="/inference"]|)
    assert has_element?(home, ~s|#home-grow a[href="/devices/new"]|, "Add a device")
    refute has_element?(home, "#home-advice")
    refute render(home) =~ "move them from each agent"

    {:ok, accounts, _html} = live(conn, "/inference")
    assert has_element?(accounts, "#account-#{ctx.a.id} summary", "At its weekly limit")

    {:ok, account, html} = live(conn, "/accounts/#{ctx.a.id}")
    assert html =~ "Weekly limit"
    assert has_element?(account, "#account-limits")
    refute html =~ "can be moved to another account"

    Accounts.observe(ctx.b.id, limit)
    {:ok, home, _html} = live(conn, "/")
    refute has_element?(home, "#home-advice")
    refute render(home) =~ "Every account is at its limit"
  end

  test "Fleet keeps to its figures and agent rows", %{conn: conn} = ctx do
    agent(ctx)
    {:ok, fleet, _html} = live(conn, "/activity")
    refute render(fleet) =~ "Usage includes cached tokens"
    refute has_element?(fleet, "#fleet-advice")
    assert has_element?(fleet, "#agents-day")
    refute has_element?(fleet, "#fleet-accounts")
    refute has_element?(fleet, "#fleet-machines")
  end

  test "a token typed into a form is never written to a log" do
    assert %{"name" => "work", "token" => "[FILTERED]"} =
             Phoenix.Logger.filter_values(%{"name" => "work", "token" => "tok-secret"})
  end

  test "pages may load nothing from anywhere else", %{conn: conn} do
    [policy] = conn |> get("/") |> get_resp_header("content-security-policy")
    assert policy =~ "default-src 'self'" and policy =~ "img-src 'self' data: blob:"
  end

  test "the toolbar names the model and separates the agent's resources from the draft", ctx do
    agent = agent(ctx, %{"name" => "billing", "model" => "opus"})
    {:ok, view, _html} = live(ctx.conn, "/agents/#{agent.id}")
    assert has_element?(view, "header button#using", "Opus")
    assert has_element?(view, "header #using-menu[role=dialog]")
    refute has_element?(view, "#composer #using, #composer #using-menu")

    assert has_element?(view, "#using-menu-machine summary", "Machine")
    refute has_element?(view, "#using-menu a[href^='/machines/']")
    refute has_element?(view, "#using-menu-usage", "CPU")

    Loopyard.Vitals.record(agent.machine_id, %{
      "cpus" => 8,
      "cpu" => 200.0,
      "mem_total_kb" => 16_000_000,
      "mem_used_kb" => 8_000_000,
      "disk_total_kb" => 100_000_000,
      "disk_free_kb" => 40_000_000,
      "procs" => []
    })

    :sys.get_state(Loopyard.Vitals)
    view |> element("#using-menu-machine summary") |> render_click()

    for text <- [agent.folder, "CPU", "25%", "Memory", "50%", "Disk", "60%"] do
      assert has_element?(view, "#using-menu-usage", text)
    end

    refute has_element?(view, "#using-menu [data-agent-usage]")
    assert has_element?(view, "#using-menu-model button[aria-checked=true]", "Opus")
    assert has_element?(view, "#using-menu-effort summary", "Effort")
    assert has_element?(view, "#using-menu-account summary", ctx.a.name)
    refute has_element?(view, "#using-menu details[open]")
    refute has_element?(view, "#model-side-pop [data-account-choices]")
    refute has_element?(view, "#panel #using-menu")
    # A model goes by its name; "default" names nothing and is never shown.
    refute render(view) =~ ~r/default/i

    view |> element("#using-menu-effort button", "Extra high") |> render_click()
    assert Loopyard.Agents.get(agent.id).effort == "xhigh"
    refute has_element?(view, "#using", "Extra high")
    assert has_element?(view, "#using-menu-effort summary", "Extra high")
    assert has_element?(view, ~s|#using-menu button[aria-checked="true"]|, "Extra high")
  end

  test "account choices in the toolbar and native picker move the same agent", ctx do
    {agent, chat, _} = open_agent(ctx.conn, ctx)
    {:ok, sheet, _} = live(ctx.conn, "/agents/#{agent.id}/model")

    for {view, scope, from, to} <- [
          {chat, "#using-menu-account", ctx.a, ctx.b},
          {sheet, "#model-sheet-account", ctx.b, ctx.a}
        ] do
      eventually(fn -> has_element?(view, scope <> " summary", from.name) end)

      assert has_element?(
               view,
               ~s|#{scope} [data-account-choice="#{from.id}"][aria-checked=true][disabled]|
             )

      choice = ~s|#{scope} [data-account-choice="#{to.id}"][phx-value-mode=drain]:not([disabled])|
      eventually(fn -> has_element?(view, choice) end)
      view |> element(choice) |> render_click()
      eventually(fn -> Agents.get(agent.id).account_id == to.id end)

      eventually(
        fn -> has_element?(chat, "#using-menu-account summary", to.name) end,
        "chat showing #{to.name}"
      )

      eventually(
        fn -> has_element?(sheet, "#model-sheet-account summary", to.name) end,
        "sheet showing #{to.name}"
      )
    end
  end

  test "what was attached is listed with its folder and can be removed", %{conn: conn} = ctx do
    agent = agent(ctx, %{"name" => "Site"})

    saved =
      Loopyard.Uploads.keep(agent.id, "/runner/files/" <> agent.id, [
        %{media_type: "text/plain", text: "a,b\n1,2\n", name: "table.csv"},
        %{media_type: "image/jpeg", data: Base.encode64("jpeg bytes"), name: "desk.HEIC"}
      ])

    assert saved == [
             "/runner/files/#{agent.id}/table.csv",
             "/runner/files/#{agent.id}/desk.jpg"
           ]

    {:ok, page, _html} = live(conn, "/agents/#{agent.id}/files")
    refute render(page) =~ "No attachments yet"
    assert has_element?(page, "#files-facts", "Machine")
    assert has_element?(page, "#files-facts", "Folder")
    assert page |> element("#files") |> render() =~ "table.csv"
    assert page |> element("#files") |> render() =~ "desk.jpg"

    refute render_click(page, "remove", %{"name" => "table.csv"}) =~ "table.csv"
    assert [%{"name" => "desk.jpg"}] = Loopyard.Uploads.list(agent.id)
    assert render_click(page, "remove", %{"name" => "desk.jpg"}) =~ "No attachments yet"
    refute has_element?(page, "#files")
    refute has_element?(page, "#files-facts")
  end

  test "the way down to the latest, and its New, are ink: conspicuous, and neither Send's iris nor flame",
       %{conn: conn} = ctx do
    {_agent, view, _html} = open_agent(conn, ctx)
    assert has_element?(view, "button[data-box-down].bg-brand-ink")
    assert has_element?(view, ~s|button[data-box-down][class~="dark:bg-neutral-700"]|)
    refute has_element?(view, "button[data-box-down].bg-brand-flame")
    refute has_element?(view, "button[data-box-down].bg-brand-iris")
  end
end
