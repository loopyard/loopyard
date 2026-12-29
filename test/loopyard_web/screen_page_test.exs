defmodule LoopyardWeb.ScreenPageTest do
  # Screen on a machine's page: the row reads what the machine says of its
  # screen (its "services" fact) and the server's switch, only an owner
  # sees it, and where a screen can be opened the row opens its page, which
  # draws noVNC (its own script) for an owner. Machines are attached as the
  # test process.
  use Loopyard.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @endpoint LoopyardWeb.Endpoint

  setup do
    {machine, _link} = joined("Studio #{System.unique_integer([:positive])}")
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

  defp row(view), do: view |> element("#setting-screen-page") |> render() |> text()

  defp text(html),
    do:
      html
      |> String.replace(~r/<[^>]*>/, " ")
      |> String.replace("&#39;", "'")
      |> String.split()
      |> Enum.join(" ")

  test "available and on: the row opens the screen in a window of its own", ctx do
    attach(ctx, %{"shell" => "available", "screen" => "available"})
    view = page(ctx.conn, ctx)
    assert row(view) =~ "Screen Open"
    html = view |> element("#setting-screen-page") |> render()
    assert html =~ ~s(href="/machines/#{ctx.mac.id}/screen")
    assert html =~ ~s(data-shell="window")
    line = view |> element("#screen-line") |> render() |> text()
    assert line =~ "asks for its own login"
    refute render(view) =~ "—"

    # Turned off here: Off, with Turn on; the terminal's switch untouched.
    view |> element("#screen-off") |> render_click()
    assert Machines.get(ctx.mac.id).screen == false
    assert Machines.get(ctx.mac.id).terminal == true
    assert row(view) =~ "Screen Off"
    view |> element("#setting-screen-page") |> render_click()
    view |> element("#screen-change") |> render_click()
    assert Machines.get(ctx.mac.id).screen == true
    assert row(view) =~ "Screen Open"
  end

  test "the screen page draws the viewer for an owner, its script its own", ctx do
    attach(ctx, %{"shell" => "available", "screen" => "available"})
    {:ok, view, html} = live(ctx.conn, "/machines/#{ctx.mac.id}/screen")
    assert has_element?(view, ~s(#screen[phx-hook="Screen"][data-machine="#{ctx.mac.id}"]))
    assert html =~ ~s(data-src="/assets/screen.js)
    assert html =~ "asks for its own user name and password"
    assert html |> String.split() |> Enum.join(" ") =~ "Loopyard does not see or keep them"
    assert html =~ "Reconnect"

    # The machine's login form has no LiveView binding and no field names:
    # nothing typed in it can become an event or a form's params.
    form = view |> element("#screen form") |> render()
    refute form =~ "phx-"
    refute form =~ "name="

    # noVNC is in screen.js alone, not in the app's own script.
    app = File.read!(Application.app_dir(:loopyard, "priv/static/assets/app.js"))
    screen = File.read!(Application.app_dir(:loopyard, "priv/static/assets/screen.js"))
    assert screen =~ "credentialsrequired"
    refute app =~ "credentialsrequired"
    assert screen =~ "LoopyardScreen"
  end

  test "the screen page refuses a member, and says why it cannot open", ctx do
    attach(ctx, %{"shell" => "available", "screen" => "available"})
    member = Loopyard.TestSession.conn(build_conn(), "Morgan", "member")
    {:ok, _view, html} = live(member, "/machines/#{ctx.mac.id}/screen")
    assert html =~ "Only an owner opens a machine&#39;s screen."
    refute html =~ ~s(phx-hook="Screen")

    :ok = Machines.set_screen(ctx.mac.id, false, owner())
    {:ok, _view, html} = live(ctx.conn, "/machines/#{ctx.mac.id}/screen")
    assert html =~ "Screen sharing is turned off for"
    refute html =~ ~s(phx-hook="Screen")

    :ok = Machines.set_screen(ctx.mac.id, true, owner())
    attach(ctx, %{"shell" => "available", "screen" => "refused"})
    {:ok, _view, html} = live(ctx.conn, "/machines/#{ctx.mac.id}/screen")
    assert html =~ "--no-screen"

    {:ok, _view, html} = live(ctx.conn, "/machines/nothing-here/screen")
    assert html =~ "There is no such machine."
  end

  test "Screen Sharing off on that Mac says where the switch is, and never turns it on", ctx do
    attach(ctx, %{"shell" => "available", "screen" => "off"})
    view = page(ctx.conn, ctx)
    assert row(view) =~ "Screen Off on that Mac"
    view |> element("#setting-screen-page") |> render_click()
    said = view |> element("#machine-screen") |> render() |> text()
    assert said =~ "Screen Sharing is off on #{ctx.mac.name}"
    assert said =~ "as an administrator, in System Settings, General, Sharing"
    # Loopyard's own switch is still there.
    assert has_element?(view, "#screen-change")
  end

  test "set up with --no-screen, or a system with none: says so, with no switch", ctx do
    attach(ctx, %{"shell" => "available", "screen" => "refused"})
    view = page(ctx.conn, ctx)
    assert row(view) =~ "Screen Set up without it"
    view |> element("#setting-screen-page") |> render_click()
    assert render(view) =~ "--no-screen"
    refute has_element?(view, "#screen-change")
    refute has_element?(view, "#screen-off")

    attach(ctx, %{"shell" => "available", "screen" => "unsupported"})
    view = page(ctx.conn, ctx)
    assert row(view) =~ "Screen Not on this system"
    refute has_element?(view, "#screen-off")
  end

  test "not linked says so", ctx do
    view = page(ctx.conn, ctx)
    assert row(view) =~ "Screen Not linked"
  end

  test "the Ports page lists a machine's screen as a port of the machine, for owners", ctx do
    attach(ctx, %{"shell" => "available", "screen" => "available"})
    {:ok, view, _} = live(ctx.conn, "/ports")
    row = view |> element("#screen-#{ctx.mac.id}") |> render()
    assert text(row) =~ "Screen sharing"
    assert text(row) =~ ctx.mac.name

    assert view |> element("#screen-#{ctx.mac.id}-open") |> render() =~
             ~s(href="/machines/#{ctx.mac.id}/screen")

    member = Loopyard.TestSession.conn(build_conn(), "Morgan", "member")
    {:ok, view, _} = live(member, "/ports")
    refute has_element?(view, "#screen-#{ctx.mac.id}")

    # Screen Sharing off on that Mac is not an open port: its own page says so.
    attach(ctx, %{"shell" => "available", "screen" => "off"})
    {:ok, view, _} = live(ctx.conn, "/ports")
    refute has_element?(view, "#screen-#{ctx.mac.id}")
    attach(ctx, %{"shell" => "available", "screen" => "available"})

    :ok = Machines.set_screen(ctx.mac.id, false, owner())
    {:ok, view, _} = live(ctx.conn, "/ports")
    refute has_element?(view, "#screen-#{ctx.mac.id}")
  end

  test "a member sees no Screen row", ctx do
    attach(ctx, %{"shell" => "available", "screen" => "available"})
    member = Loopyard.TestSession.conn(build_conn(), "Morgan", "member")
    {:ok, view, _} = live(member, "/machines/#{ctx.mac.id}")
    refute has_element?(view, "#machine-screen")
    # And a member's event changes nothing.
    render_click(view, "screen", %{"id" => ctx.mac.id, "on" => "false"})
    assert Machines.get(ctx.mac.id).screen == true
  end

  # --- which thing Screen offers, by where the page was opened ---

  @mac_ua "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 Safari/605.1.15"
  @iphone_ua "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 Mobile/15E148"

  # A machine that can show a screen in Screen Sharing, attached through a
  # process of its own (gone when the test is).
  defp viewer_machine(id, extra) do
    holder = spawn(fn -> Process.sleep(:infinity) end)
    on_exit(fn -> Process.exit(holder, :kill) end)

    facts =
      Map.merge(
        %{"os" => "unix/darwin", "services" => %{"screen-viewer" => "available"}},
        extra
      )

    :ok = Machines.attach(id, holder, facts, [], if(id == "local", do: :local, else: :direct))
  end

  defp desk(seen_at) do
    {machine, _} = joined("Desk #{System.unique_integer([:positive])}")
    on_exit(fn -> Machines.remove(machine.id) end)
    viewer_machine(machine.id, %{"seen_at" => seen_at})
    machine
  end

  defp from(conn, ip, ua) do
    conn
    |> Plug.Test.put_peer_data(%{address: ip, port: 50_000, ssl_cert: nil})
    |> Plug.Conn.put_req_header("user-agent", ua)
  end

  test "on this server's own Mac, Screen opens Screen Sharing here", ctx do
    attach(ctx, %{"screen" => "available"})
    Machines.local()
    viewer_machine("local", %{})
    view = page(from(ctx.conn, {127, 0, 0, 1}, @mac_ua), ctx)

    row = view |> element("#setting-screen-page") |> render()
    assert row =~ ~s(phx-click="screen_share")
    assert row =~ ~s(phx-value-at="local")
    refute row =~ "/screen\""

    assert view |> element("#screen-line") |> render() |> text() =~
             "in Screen Sharing on this Mac"

    # Pressed: the one calm line says what is happening. (The server's own
    # runner here is only a stand-in, so it goes no further.)
    view |> element("#setting-screen-page") |> render_click()

    assert view |> element("#screen-line") |> render() |> text() =~
             "Opening Screen Sharing on this Mac."
  end

  test "on a joined Mac, matched by the address its link comes from", ctx do
    attach(ctx, %{"screen" => "available"})
    desk = desk("192.168.1.20")
    view = page(from(ctx.conn, {192, 168, 1, 20}, @mac_ua), ctx)
    row = view |> element("#setting-screen-page") |> render()
    assert row =~ ~s(phx-value-at="#{desk.id}")
    refute has_element?(view, "#screen-open-on")

    # An event naming a machine the page did not offer does nothing.
    render_click(view, "screen_share", %{"at" => ctx.mac.id})
    refute view |> element("#screen-line") |> render() =~ "Opening"
  end

  test "where it cannot be told, Open on lists the machines, and the page's viewer last", ctx do
    attach(ctx, %{"screen" => "available"})
    one = desk("192.168.1.20")
    two = desk("192.168.1.20")
    view = page(from(ctx.conn, {192, 168, 1, 20}, @mac_ua), ctx)

    view |> element("#setting-screen-page") |> render_click()
    list = view |> element("#screen-open-on") |> render()
    assert text(list) =~ "#{one.name}"
    assert text(list) =~ "#{two.name}"
    assert list =~ ~s(phx-value-at="#{one.id}")

    assert view |> element("#screen-in-page") |> render() =~
             ~s(href="/machines/#{ctx.mac.id}/screen")

    assert view |> element("#screen-line") |> render() |> text() =~
             "in Screen Sharing, for owners"

    refute render(view) =~ "—"
  end

  test "through the relay, Open on lists the machines that can", ctx do
    attach(ctx, %{"screen" => "available"})
    one = desk("10.0.0.5")
    app = @mac_ua <> " LoopyardShell/140"
    conn = ctx.conn |> from({127, 0, 0, 1}, app) |> LoopyardWeb.Relayed.mark()
    view = page(conn, ctx)
    view |> element("#setting-screen-page") |> render_click()
    assert view |> element("#screen-open-on") |> render() =~ ~s(phx-value-at="#{one.id}")
  end

  test "a phone, or a computer that is no machine here, keeps the page's own viewer", ctx do
    attach(ctx, %{"screen" => "available"})
    Machines.local()
    viewer_machine("local", %{})
    desk("192.168.1.20")

    for conn <- [
          from(ctx.conn, {127, 0, 0, 1}, @iphone_ua),
          from(ctx.conn, {192, 168, 1, 99}, @mac_ua)
        ] do
      view = page(conn, ctx)
      html = view |> element("#setting-screen-page") |> render()
      assert html =~ ~s(href="/machines/#{ctx.mac.id}/screen")
      refute html =~ "screen_share"
      assert view |> element("#screen-line") |> render() |> text() =~ "asks for its own login"
    end
  end

  describe "opened from a reply's vnc:// link" do
    test "at a Mac that is known, Screen Sharing opens there at once", ctx do
      attach(ctx, %{"screen" => "available"})
      desk("192.168.1.20")
      conn = from(ctx.conn, {192, 168, 1, 20}, @mac_ua)
      {:ok, view, first} = live(conn, "/machines/#{ctx.mac.id}/screen?in=viewer")
      # The page's own viewer never starts under it.
      refute first =~ ~s(phx-hook="Screen")
      assert view |> element("#screen-sharing-said") |> render() =~ "Screen Sharing on this Mac"

      view |> element("#screen-in-page") |> render_click()
      assert has_element?(view, ~s(#screen[phx-hook="Screen"]))
      refute has_element?(view, "#screen-sharing")
    end

    test "at the machine it names, it says so rather than open a screen in itself", ctx do
      viewer_machine(ctx.mac.id, %{
        "seen_at" => "192.168.1.20",
        "services" => %{"screen" => "available", "screen-viewer" => "available"}
      })

      conn = from(ctx.conn, {192, 168, 1, 20}, @mac_ua)
      {:ok, view, _} = live(conn, "/machines/#{ctx.mac.id}/screen?in=viewer")
      assert view |> element("#screen-sharing-said") |> render() =~ "You are at #{ctx.mac.name}"
      refute has_element?(view, "#screen-in-page")
    end

    test "through the relay, the person picks which Mac, never the one shown", ctx do
      attach(ctx, %{"screen" => "available", "screen-viewer" => "available"})
      one = desk("10.0.0.5")

      conn =
        ctx.conn
        |> from({127, 0, 0, 1}, @mac_ua <> " LoopyardShell/140")
        |> LoopyardWeb.Relayed.mark()

      {:ok, view, _} = live(conn, "/machines/#{ctx.mac.id}/screen?in=viewer")
      assert has_element?(view, "#screen-on-#{one.id}")
      refute has_element?(view, "#screen-on-#{ctx.mac.id}")
      view |> element("#screen-on-#{one.id}") |> render_click()
      assert view |> element("#screen-sharing-said") |> render() =~ one.name
    end

    test "a phone gets the page's own viewer, and a member is refused", ctx do
      attach(ctx, %{"screen" => "available"})
      conn = from(ctx.conn, {192, 168, 1, 50}, @iphone_ua)
      {:ok, view, _} = live(conn, "/machines/#{ctx.mac.id}/screen?in=viewer")
      assert has_element?(view, ~s(#screen[phx-hook="Screen"]))

      member = Loopyard.TestSession.conn(build_conn(), "Morgan", "member")
      {:ok, view, _} = live(member, "/machines/#{ctx.mac.id}/screen?in=viewer")
      assert has_element?(view, "#screen-refused")
      refute has_element?(view, "#screen-sharing")
    end
  end
end
