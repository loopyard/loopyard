defmodule LoopyardWeb.TerminalPageTest do
  # Terminal on a machine's page and its own page: the row reads what the
  # machine says it offers (its "services" fact) and the server's switch,
  # only an owner sees it or opens one, and the page has the terminal's
  # hook only where a terminal can open. Machines are attached as the test
  # process.
  use Loopyard.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias LoopyardWeb.InstallController

  @endpoint LoopyardWeb.Endpoint

  setup do
    {machine, _link} = joined("term-#{System.unique_integer([:positive])}")
    on_exit(fn -> Machines.remove(machine.id) end)
    {:ok, conn: Loopyard.TestSession.conn(build_conn(), "Pat", "owner"), mac: machine}
  end

  defp attach(ctx, services) do
    facts = if services, do: %{"services" => services}, else: %{}
    :ok = Machines.attach(ctx.mac.id, self(), facts, [], :direct)
  end

  defp page(conn, ctx) do
    {:ok, view, _html} = live(conn, "/machines/#{ctx.mac.id}")
    view
  end

  defp row(view), do: view |> element("#setting-terminal-page") |> render() |> text()

  defp text(html),
    do: html |> String.replace(~r/<[^>]*>/, " ") |> String.split() |> Enum.join(" ")

  @available %{"shell" => "available", "screen" => "unsupported"}

  test "available and on: the row opens the terminal in a window of its own", ctx do
    attach(ctx, @available)
    view = page(ctx.conn, ctx)
    assert row(view) =~ "Terminal Open"
    html = view |> element("#setting-terminal-page") |> render()
    assert html =~ ~s(href="/machines/#{ctx.mac.id}/terminal")
    assert html =~ ~s(data-shell="window")
    assert view |> element("#terminal-line") |> render() |> text() =~ "A login shell on"

    # Turned off here: the row says Off and offers Turn on.
    view |> element("#terminal-off") |> render_click()
    assert Machines.get(ctx.mac.id).terminal == false
    assert row(view) =~ "Terminal Off"
    view |> element("#setting-terminal-page") |> render_click()
    assert view |> element("#terminal-change") |> render() =~ "Turn on"
    view |> element("#terminal-change") |> render_click()
    assert Machines.get(ctx.mac.id).terminal == true
    assert row(view) =~ "Terminal Open"
  end

  test "a machine from before services were said counts as allowing", ctx do
    attach(ctx, nil)
    assert row(page(ctx.conn, ctx)) =~ "Terminal Open"
  end

  test "set up with --no-shell: says so, with no switch that pretends otherwise", ctx do
    attach(ctx, %{"shell" => "refused", "screen" => "refused"})
    view = page(ctx.conn, ctx)
    assert row(view) =~ "Terminal Set up without it"
    view |> element("#setting-terminal-page") |> render_click()
    assert render(view) =~ "--no-shell"
    refute has_element?(view, "#terminal-change")
    refute has_element?(view, "#terminal-off")
  end

  test "a system with no shell says so, with no switch, and the server refuses it", ctx do
    attach(ctx, %{"shell" => "unsupported", "screen" => "unsupported"})
    view = page(ctx.conn, ctx)
    assert row(view) =~ "Terminal Not on this system"
    view |> element("#setting-terminal-page") |> render_click()
    refute has_element?(view, "#terminal-change")
    refute has_element?(view, "#terminal-off")

    {person, device, _} = Loopyard.TestSession.device("Pat", "owner")

    assert {:error, :unsupported} =
             Loopyard.Terminals.open(ctx.mac.id, {:person, person.id, device.id}, %{
               rows: 24,
               cols: 80
             })

    {:ok, _view, html} = live(ctx.conn, "/machines/#{ctx.mac.id}/terminal")
    assert html =~ "has no terminal Loopyard can open yet"
    refute html =~ ~s(phx-hook="Terminal")
  end

  test "a member sees no Terminal row and the terminal page refuses them", ctx do
    attach(ctx, @available)
    member = Loopyard.TestSession.conn(build_conn(), "Morgan", "member")
    {:ok, view, _} = live(member, "/machines/#{ctx.mac.id}")
    refute has_element?(view, "#machine-terminal")

    {:ok, _view, html} = live(member, "/machines/#{ctx.mac.id}/terminal")
    assert html =~ "Only an owner opens a terminal."
    refute html =~ ~s(phx-hook="Terminal")
  end

  test "the terminal page has the terminal for an owner, and its script is its own", ctx do
    attach(ctx, @available)
    {:ok, view, html} = live(ctx.conn, "/machines/#{ctx.mac.id}/terminal")
    assert has_element?(view, ~s(#terminal[phx-hook="Terminal"][data-machine="#{ctx.mac.id}"]))
    assert html =~ ~s(data-src="/assets/terminal.js)
    assert html =~ "Reconnect"
    # The app's own script does not carry xterm.
    refute File.read!(Application.app_dir(:loopyard, "priv/static/assets/app.js")) =~
             "xterm-helper-textarea"
  end

  test "off, offline and unknown say why on the terminal page", ctx do
    attach(ctx, @available)
    :ok = Machines.set_terminal(ctx.mac.id, false, owner())
    {:ok, _view, html} = live(ctx.conn, "/machines/#{ctx.mac.id}/terminal")
    assert html =~ "Terminal is turned off for #{ctx.mac.name}."

    {:ok, _view, html} = live(ctx.conn, "/machines/nothing-here/terminal")
    assert html =~ "There is no such machine."
  end

  test "a machine not linked just now still has the terminal: its socket says so", ctx do
    # As a page finds it when it comes back a moment after this server
    # restarted: the terminal it has open is not taken away.
    {:ok, view, _html} = live(ctx.conn, "/machines/#{ctx.mac.id}/terminal")
    refute Machines.attached?(ctx.mac.id)
    assert has_element?(view, ~s(#terminal[phx-hook="Terminal"]))
    refute has_element?(view, "#terminal-refused")
    assert Loopyard.Terminals.gate(ctx.mac.id, :command_line) == {:error, :offline}
    assert Loopyard.Terminals.words(:offline, "Mini") == "Mini is not linked right now."
  end

  test "Add a machine's other command carries the flags the machine keeps", ctx do
    conn = ctx.conn
    {:ok, view, _} = live(get(conn, "https://www.example.com:4040/machines/new"))

    assert has_element?(view, "#join-line")

    refute view |> element("#join-line") |> render() =~ "--no-"

    view
    |> element("#join-without")
    |> render_change(%{"without" => ["", "shell"]})

    assert view |> element("#join-line") |> render() =~ "| bash -s -- --no-shell"
    assert view |> element("#join-without-line") |> render() |> text() =~ "refuses a terminal"

    view
    |> element("#join-without")
    |> render_change(%{"without" => ["", "shell", "screen"]})

    assert view |> element("#join-line") |> render() =~ "| bash -s -- --no-shell --no-screen"

    assert InstallController.line("https://a:4040", "c", []) =~ ~r/\| bash\z/

    assert InstallController.line("https://a:4040", "c", ["screen"]) =~
             ~r/\| bash -s -- --no-screen\z/
  end

  test "the join script passes on --no-shell, --no-screen and --no-awake and nothing else" do
    code = Machines.invite()

    script =
      build_conn() |> get("https://www.example.com:4040/machines/join/#{code}") |> response(200)

    assert script =~ ~s(--no-shell|--no-screen|--no-awake\) without="$without $flag")
    assert script =~ ~s(--join="$code"$without </dev/null)
    assert script |> String.trim_trailing() |> String.ends_with?(~s(\njoin_machine "$@"))
  end
end
