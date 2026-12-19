defmodule LoopyardWeb.ConnectTest do
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Loopyard.{Connect, ServerKey}

  @endpoint LoopyardWeb.Endpoint

  defp conn, do: Loopyard.TestSession.conn(build_conn(), "Tester")

  # As if the server had been started with --lan on port 4040.
  defp listening_on_network do
    was = Application.get_env(:loopyard, LoopyardWeb.Endpoint)

    https = [
      ip: {0, 0, 0, 0},
      port: 4040,
      certfile: ServerKey.certfile(),
      keyfile: ServerKey.keyfile()
    ]

    Application.put_env(:loopyard, LoopyardWeb.Endpoint, Keyword.put(was, :https, https))
    ExUnit.Callbacks.on_exit(fn -> Application.put_env(:loopyard, LoopyardWeb.Endpoint, was) end)
  end

  test "the link names the address, the key and the server, and nothing else" do
    link = Connect.link("https://10.0.1.77:4040", "Studio")
    %URI{scheme: "loopyard", host: "connect", query: query} = URI.parse(link)

    assert URI.decode_query(query) == %{
             "url" => "https://10.0.1.77:4040",
             "key" => ServerKey.pin(),
             "name" => "Studio"
           }
  end

  test "an address is named for the network it is on" do
    assert Connect.kind("100.101.102.103") == "Tailscale"
    assert Connect.kind("studio.tail1234.ts.net") == "Tailscale"
    assert Connect.kind("192.168.1.20") == "Wi-Fi or LAN"
    assert Connect.kind("172.20.0.4") == "Wi-Fi or LAN"
    assert Connect.kind("10.0.1.77") == "Wi-Fi or LAN"
    assert Connect.kind("8.8.8.8") == "VPN or other"
  end

  test "the terminal's code is a solid block of the four drawing characters" do
    lines = "loopyard://connect?url=x" |> Connect.terminal() |> String.split("\n")
    widths = lines |> Enum.map(&String.length/1) |> Enum.uniq()
    assert [_] = widths
    assert Enum.all?(lines, &(&1 =~ ~r/\A[█▀▄ ]+\z/u))
  end

  test "on a Loopyard that listens on its own computer only, the page says how to open it" do
    {:ok, _view, html} = live(conn(), "/devices/new")
    assert html =~ ~s(id="made-unreachable")
    assert html =~ "loopyard server start --lan"
    assert html =~ "turn on remote access"
    refute html =~ "loopyard://"
  end

  test "listening on the network, the page shows the app its link: a code, a link to copy, and the key to check" do
    listening_on_network()
    [{first, _} | _] = Connect.addresses()
    {:ok, view, _html} = live(conn(), "/devices/new")
    link = "loopyard://connect?url=" <> URI.encode_www_form(first)

    assert has_element?(view, ~s(#add-app-qr[data-link^="#{link}"] svg))
    assert has_element?(view, ~s(button#add-app-copy[data-text^="#{link}"]))
    # The end of the key, as the app shows it, to be checked there.
    tail = ServerKey.pin() |> String.trim_trailing("=") |> String.slice(-8, 8)
    assert view |> element("#add-key") |> render() =~ "…" <> tail
    # Remote access is off: said, with where to turn it on.
    assert has_element?(view, ~s(#add-local a[href="/remote"]))
    # No choice of addresses to make.
    refute render(view) =~ ~s(phx-value-at=)

    # The link names this page's own asking link as where the app starts,
    # so the app's asking is tied to this page. It lets nobody in.
    data = view |> element("#add-app-copy") |> render()
    [_, page] = Regex.run(~r/page=([^&"]+)/, data)
    page = URI.decode_www_form(page)
    assert String.starts_with?(page, first <> "/join/")
    code = String.replace_prefix(page, first <> "/join/", "")
    assert {:ok, %{"kind" => "ask"}} = Loopyard.Links.peek(code)

    app =
      Plug.Conn.put_req_header(
        build_conn(),
        "user-agent",
        "Mozilla/5.0 (iPhone) LoopyardShell/70"
      )

    assert redirected_to(get(app, "/join/#{code}")) == "/welcome?ask=#{code}"
    assert render(view) =~ "Opened on"
    # Run out, the app is not shown a dead link: the sign-in page asks for it.
    Loopyard.Links.cancel(code)
    assert redirected_to(get(app, "/join/#{code}")) == "/welcome"
  end

  test "adding the app is two steps: the code with its link under it, then Allow; the app can share the link" do
    listening_on_network()
    {:ok, view, _html} = live(conn(), "/devices/new")
    assert render(view) =~ "Connect the Loopyard app on another device"
    assert has_element?(view, ~s(#add-needs-app a[href="https://loopyard.ai/apps"]))
    assert view |> element("#add-steps") |> render() |> String.split("<li") |> length() == 3
    # A browser has no share sheet worth offering for the app's own link.
    refute has_element?(view, "#add-app-share")

    app =
      Plug.Conn.put_req_header(conn(), "user-agent", "Mozilla/5.0 (Macintosh) LoopyardShell/99")

    {:ok, view, _html} = live(app, "/devices/new")
    assert has_element?(view, "#add-app-qr svg")
    assert has_element?(view, "button#add-app-copy")
    assert has_element?(view, ~s(button#add-app-share[data-text^="loopyard://connect"]))
    # In the app there is no button to open it in the app.
    refute has_element?(view, "#add-app-open")
  end

  test "the app's asking is heard on Add a device, even when it asked before the page was opened" do
    listening_on_network()

    app =
      Plug.Conn.put_req_header(
        build_conn(),
        "user-agent",
        "Mozilla/5.0 (iPhone) LoopyardShell/66"
      )

    {:ok, waiting, html} = live(app, "/welcome")
    assert html =~ "Connect this phone"
    html = waiting |> element("#welcome-start") |> render_click()
    [_, shown] = Regex.run(~r/aria-label="Code (\d{3} \d{3})"/, html)
    digits = String.replace(shown, " ", "")

    # Add a device shows it with the same code, to compare, and Allow.
    {:ok, view, _html} = live(conn(), "/devices/new")
    assert has_element?(view, ~s(#asking-0-digits[aria-label="Code #{shown}"]))
    assert has_element?(view, ~s(#add-steps li[aria-current="step"]), "Allow it here")
    Process.sleep(120)
    view |> element("#asking-0-allow") |> render_click()
    assert has_element?(view, "#add-done")
    assert render(waiting) =~ ~s(id="welcome-paired")
  end

  test "a device asking to be let in is said at the top of the column on every signed-in page, while it waits" do
    listening_on_network()

    # Someone signed in, on a page that has nothing to do with devices.
    {:ok, page, _html} = live(conn(), "/machines")
    rail = find_live_child(page, "rail")
    refute render(rail) =~ "is asking to connect"

    app =
      Plug.Conn.put_req_header(
        build_conn(),
        "user-agent",
        "Mozilla/5.0 (iPhone) LoopyardShell/133"
      )

    {:ok, waiting, _html} = live(app, "/welcome")
    html = waiting |> element("#welcome-start") |> render_click()
    [_, shown] = Regex.run(~r/aria-label="Code (\d{3} \d{3})"/, html)
    digits = String.replace(shown, " ", "")

    # Said where they are looking, with its code, leading to where it is allowed.
    assert has_element?(
             rail,
             ~s|a#rail-asking-#{digits}[href="/devices/asking"]|,
             "iPhone is asking to connect"
           )

    assert render(rail) =~ shown

    # A page opened after it asked says it too.
    {:ok, later, _html} = live(conn(), "/ports")
    assert has_element?(find_live_child(later, "rail"), "#rail-asking-#{digits}")

    # Where it leads is that device alone: what it is, its code, and Allow.
    {:ok, asking, _html} = live(conn(), "/devices/asking")
    assert has_element?(asking, ~s(#asking-0-digits[aria-label="Code #{shown}"]))
    assert has_element?(asking, "#asking-0", "Loopyard app on iPhone")
    Process.sleep(120)
    asking |> element("#asking-0-allow") |> render_click()
    assert has_element?(asking, "#asking-done", "is signed in")
    assert render(waiting) =~ ~s(id="welcome-paired")
    send(rail.pid, :asking)
    refute has_element?(rail, "#rail-asking-#{digits}")
  end

  test "with nothing asking, the page of what is asking says so and how a device gets there" do
    {:ok, view, _html} = live(conn(), "/devices/asking")
    assert has_element?(view, "#asking-none", "No device is asking")
    refute has_element?(view, "#asking")
  end

  test "a new Loopyard's home page leads to Add a device" do
    # Someone new, so with the one device: the card is for exactly them.
    one = Loopyard.TestSession.conn(build_conn(), "Solo #{System.unique_integer([:positive])}")
    {:ok, _view, html} = live(one, "/")
    assert html =~ ~s(id="home-phone")
    assert html =~ ~s(href="/devices/new")
  end

  describe "Open in the app" do
    test "is offered from any page, and remembers the page it was pressed on" do
      page =
        conn()
        |> Plug.Conn.put_req_header("referer", "http://www.example.com/inference")
        |> get("/app/here")

      assert redirected_to(page) == "/app?at=%2Finference"
      assert redirected_to(get(conn(), "/app/here")) == "/app"

      {:ok, home, html} = live(conn(), "/")
      assert html =~ ~s(id="home-open-app")
      assert html =~ ~s(id="home-app-store")
      assert render(find_live_child(home, "rail")) =~ ~s(id="rail-app")
    end

    test "with no address the app can reach, it says to turn on remote access" do
      {:ok, view, html} = live(conn(), "/app")
      assert has_element?(view, "#app-unreachable a[href='/remote']")
      refute html =~ "loopyard://"
    end

    test "the link says where this Loopyard is and which page to start at, and signs nobody in" do
      listening_on_network()
      [{first, _} | _] = Connect.addresses()
      {:ok, view, _html} = live(conn(), "/app?at=/inference")

      # Nothing happens by itself: the App Store, and the button.
      assert has_element?(view, "a#app-get[href^='https://apps.apple.com/']")

      [_, href] =
        Regex.run(~r/href="([^"]+)"/, view |> element("a#app-open") |> render())

      "loopyard://connect?" <> query = String.replace(href, "&amp;", "&")
      said = URI.decode_query(query)
      assert said["url"] == first
      assert said["key"] == ServerKey.pin()
      assert String.starts_with?(said["page"], first <> "/app/arrived/")
      assert String.ends_with?(said["page"], "?to=%2Finference")
      refute said["page"] =~ "/join/"
      [_, mark] = Regex.run(~r"/app/arrived/([\w-]+)\?", said["page"])

      assert has_element?(view, "a#app-open[href^='loopyard://connect?']")

      # An app that is not signed in gets nothing from that page: the front
      # door sends it to ask, remembering where it was going.
      ua = "Mozilla/5.0 (Macintosh) LoopyardShell/85"
      stranger = build_conn() |> Plug.Conn.put_req_header("user-agent", ua)
      turned = get(stranger, "/app/arrived/#{mark}?to=/inference")
      assert redirected_to(turned) == "/welcome"
      assert Plug.Conn.get_session(turned, "back") == "/app/arrived/#{mark}?to=/inference"
      refute has_element?(view, "#app-opened")

      # Its asking comes up on this page beside Allow, as on Add a device.
      {:ok, waiting, _html} = live(stranger, "/welcome")
      html = waiting |> element("#welcome-start") |> render_click()
      [_, shown] = Regex.run(~r/aria-label="Code (\d{3} \d{3})"/, html)
      digits = String.replace(shown, " ", "")
      assert has_element?(view, "#app-asking #asking-0")
      Process.sleep(120)
      view |> element("#asking-0-allow") |> render_click()
      refute has_element?(view, "#app-asking")

      # Signed in, the app arrives: this page hears, and the app goes on to
      # where the person was.
      app = conn() |> Plug.Conn.put_req_header("user-agent", ua)
      assert redirected_to(get(app, "/app/arrived/#{mark}?to=/inference")) == "/inference"
      assert has_element?(view, "#app-opened")
      refute has_element?(view, "#app-open")
    end

    test "a link does not send the app anywhere but this server" do
      listening_on_network()
      {:ok, view, _html} = live(conn(), "/app?at=//evil.example/x")
      refute view |> element("a#app-open") |> render() =~ "evil"

      # Nor does arriving lead off it, with a tab or anything else a
      # redirect cannot carry.
      for to <- ["//evil.example", "/\\evil.example", "/\tx", "https://evil.example"] do
        assert redirected_to(get(conn(), "/app/arrived/abcdefgh12", %{"to" => to})) == "/"
      end
    end

    test "in the app there is nothing to open: it goes back to the page" do
      app =
        conn()
        |> Plug.Conn.put_req_header("user-agent", "Mozilla/5.0 (Macintosh) LoopyardShell/85")

      assert {:error, {:live_redirect, %{to: "/inference"}}} = live(app, "/app?at=/inference")
    end
  end

  test "Home's Remote access is this Loopyard's, not the device's: on or off, to Remote access" do
    name = "Lantern #{System.unique_integer([:positive])}"
    browser = Phoenix.ConnTest.build_conn() |> Loopyard.TestSession.conn(name)

    {:ok, view, _html} = live(browser, "/home")
    assert has_element?(view, ~s(#home-remote a[href="/remote"]), "Off")
    assert has_element?(view, "#home-remote", "This network only")
    refute has_element?(view, "#home-remote", "Direct")
    refute has_element?(view, "#home-this-device")
  end

  test "the device in hand leads on to its person's others and to adding one" do
    name = "Harbor #{System.unique_integer([:positive])}"
    {person, other, _} = Loopyard.TestSession.device(name)
    {^person, device, secret} = Loopyard.TestSession.device(name)

    conn = Phoenix.ConnTest.build_conn() |> Plug.Test.init_test_session(%{"device" => secret})

    {:ok, view, _html} = live(conn, "/devices/#{device.id}")
    assert has_element?(view, "#device-face", "This device")
    assert has_element?(view, "#device-face", "#{name}'s")
    assert has_element?(view, ~s(#device-others a[href="/devices/#{other.id}"]))
    refute has_element?(view, ~s(#device-others a[href="/devices/#{device.id}"]))
    assert has_element?(view, ~s(#device-others a[href="/devices"]), "All devices")

    assert has_element?(
             view,
             ~s(#device-others a[href="/devices/new"][data-shell="push"]),
             "Add a device"
           )

    # Another of them is not in hand: no way on from its page.
    {:ok, view, _html} = live(conn, "/devices/#{other.id}")
    refute has_element?(view, "#device-others")
    assert has_element?(view, "#device-face", "#{name}'s")
  end

  test "another person's device, seen by an owner, has no way on to devices" do
    {_, theirs, _} =
      Loopyard.TestSession.device("Juniper #{System.unique_integer([:positive])}", "member")

    {:ok, view, _html} = live(conn(), "/devices/#{theirs.id}")
    assert has_element?(view, "#device-face", "Juniper")
    refute has_element?(view, "#device-others")
  end

  test "the device in hand, in the app: its page opens, and Now leads to the app's connection screen" do
    {_person, device, secret} =
      Loopyard.TestSession.device("Rover #{System.unique_integer([:positive])}")

    conn =
      Phoenix.ConnTest.build_conn()
      |> Plug.Test.init_test_session(%{"device" => secret})
      |> Plug.Conn.put_req_header("user-agent", "Mozilla/5.0 (iPhone) LoopyardShell/137")

    # It once raised: `<.link>` refuses a loopyard:// string.
    {:ok, _view, html} = live(conn, "https://10.0.1.77:4040/devices/#{device.id}")
    assert html =~ ~s(id="device-connection-now")
    assert html =~ ~s(href="loopyard://route?show=connection")
  end

  test "how this device connects is the device's: on Devices in the app, not on Remote access" do
    name = "Wayfarer #{System.unique_integer([:positive])}"

    app = fn conn, build ->
      Plug.Conn.put_req_header(conn, "user-agent", "Mozilla/5.0 (iPhone) LoopyardShell/#{build}")
    end

    conn = Phoenix.ConnTest.build_conn() |> Loopyard.TestSession.conn(name) |> app.(137)
    {:ok, _view, html} = live(conn, "https://10.0.1.77:4040/devices")
    assert html =~ ~s(id="devices-connection" href="loopyard://route?show=connection")

    {:ok, _view, html} = live(conn, "https://10.0.1.77:4040/remote")
    refute html =~ "loopyard://route"

    # A browser has no such screen.
    browser = Phoenix.ConnTest.build_conn() |> Loopyard.TestSession.conn(name)
    {:ok, _view, html} = live(browser, "/devices")
    refute html =~ "loopyard://route"
  end
end
