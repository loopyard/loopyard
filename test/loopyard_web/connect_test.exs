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
    {:ok, _view, html} = live(conn(), "/people/devices/new")
    assert html =~ ~s(id="made-unreachable")
    assert html =~ "loopyard server start --lan"
    assert html =~ "turn on remote access"
    refute html =~ "loopyard://"
  end

  test "listening on the network, the page shows the app its link: a code, a link to copy, and the key to check" do
    listening_on_network()
    [{first, _} | _] = Connect.addresses()
    {:ok, view, _html} = live(conn(), "/people/devices/new")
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

    app = Plug.Conn.put_req_header(build_conn(), "user-agent", "Mozilla/5.0 (iPhone) LoopyardShell/70")
    assert redirected_to(get(app, "/join/#{code}")) == "/welcome?ask=#{code}"
    assert render(view) =~ "Opened on"
    # Run out, the app is not shown a dead link: the sign-in page asks for it.
    Loopyard.Links.cancel(code)
    assert redirected_to(get(app, "/join/#{code}")) == "/welcome"
  end

  test "the app's asking is heard on Add a device, even when it asked before the page was opened" do
    listening_on_network()
    app = Plug.Conn.put_req_header(build_conn(), "user-agent", "Mozilla/5.0 (iPhone) LoopyardShell/66")
    {:ok, waiting, html} = live(app, "/welcome")
    assert html =~ "Now allow this device"
    [_, shown] = Regex.run(~r/aria-label="Code (\d{3} \d{3})"/, render(waiting))
    digits = String.replace(shown, " ", "")

    {:ok, view, _html} = live(conn(), "/people/devices/new")
    assert has_element?(view, "#asking-#{digits}")
    assert has_element?(view, ~s(#add-steps li[aria-current="step"]), "Allow it here")
    view |> element(~s(button[phx-value-digits="#{digits}"]), "Allow") |> render_click()
    assert has_element?(view, "#add-done")
    assert render(waiting) =~ ~s(id="welcome-paired")
  end

  test "where connecting a phone was leads to Add a device, as does a new Loopyard's home page" do
    assert redirected_to(get(conn(), "/connect")) == "/people/devices/new"

    # Someone new, so with the one device: the card is for exactly them.
    one = Loopyard.TestSession.conn(build_conn(), "Solo #{System.unique_integer([:positive])}")
    {:ok, _view, html} = live(one, "/")
    assert html =~ ~s(id="home-phone")
    assert html =~ ~s(href="/people/devices/new")
    refute html =~ ~s(href="/connect")
  end

  describe "Open in the app" do
    test "is offered from any page, and remembers the page it was pressed on" do
      page =
        conn()
        |> Plug.Conn.put_req_header("referer", "http://www.example.com/fleet")
        |> get("/app/here")

      assert redirected_to(page) == "/app?at=%2Ffleet"
      assert redirected_to(get(conn(), "/app/here")) == "/app"

      {:ok, _home, html} = live(conn(), "/")
      assert html =~ ~s(id="home-open-app")
    end

    test "with no address the app can reach, it says to turn on remote access" do
      {:ok, view, html} = live(conn(), "/app")
      assert has_element?(view, "#app-unreachable a[href='/remote']")
      refute html =~ "loopyard://"
    end

    test "one button opens the app signed in as this person, on the page they were on" do
      listening_on_network()
      [{first, _} | _] = Connect.addresses()
      {:ok, view, _html} = live(conn(), "/app?at=/fleet")

      # Tried as the page opens; with no word of the app, the steps.
      assert has_element?(view, "#app-launching[data-link^='loopyard://connect?']")
      refute has_element?(view, "#app-get")
      code = :sys.get_state(view.pid).socket.assigns.code
      send(view.pid, {:not_yet, code})
      assert has_element?(view, "#app-missing")
      assert has_element?(view, "a#app-get[href='https://loopyard.ai/apps']")
      [_, href] = Regex.run(~r/href="([^"]+)"/, view |> element("#app-open") |> render())
      href = String.replace(href, "&amp;", "&")
      "loopyard://connect?" <> query = href
      said = URI.decode_query(query)
      assert said["url"] == first
      assert said["key"] == ServerKey.pin()
      assert String.starts_with?(said["page"], first <> "/join/")
      rest = String.replace_prefix(said["page"], first <> "/join/", "")
      assert [^code, "to=%2Ffleet"] = String.split(rest, "?")

      # The app opens that page: one button, which signs it in and goes on
      # to where the person was.
      app = build_conn() |> Plug.Conn.put_req_header("user-agent", "Mozilla/5.0 (Macintosh) LoopyardShell/85")
      shown = app |> get("/join/#{code}?to=/fleet") |> html_response(200)
      assert shown =~ "as Tester"
      assert shown =~ ~s(name="to" value="/fleet")
      # The app is there: the browser's page stops offering to get it.
      assert has_element?(view, "#app-launching")
      assert render(view) =~ "The app is open"
      refute has_element?(view, "#app-get")

      done = post(app, "/join/#{code}", %{"to" => "/fleet"})
      assert redirected_to(done) == "/fleet"
      assert has_element?(view, "#app-opened")
      refute has_element?(view, "#app-open")
    end

    test "a link does not send the app anywhere but this server" do
      listening_on_network()
      {:ok, view, _html} = live(conn(), "/app?at=//evil.example/x")
      refute view |> element("#app-launching") |> render() =~ "evil"

      # While the window is away nothing is concluded; back, it is.
      code = :sys.get_state(view.pid).socket.assigns.code
      render_hook(view, "away", %{})
      send(view.pid, {:not_yet, code})
      assert has_element?(view, "#app-launching")
      render_hook(view, "back", %{})
      send(view.pid, {:not_yet, code})
      assert has_element?(view, "#app-steps")
    end

    test "in the app there is nothing to open: it goes back to the page" do
      app = conn() |> Plug.Conn.put_req_header("user-agent", "Mozilla/5.0 (Macintosh) LoopyardShell/85")
      assert {:error, {:live_redirect, %{to: "/fleet"}}} = live(app, "/app?at=/fleet")
    end
  end
end
