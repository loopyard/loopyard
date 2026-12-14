defmodule LoopyardWeb.RemotePageTest do
  # The Remote access page, against a relay in this VM.
  use Loopyard.Case, async: false

  @moduletag :relay

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Loopyard.{Remote, TestSession}

  @endpoint LoopyardWeb.Endpoint
  @public 4993
  @tunnel 4994
  @shop 4995

  setup ctx do
    dir = Path.join(System.tmp_dir!(), "remote-page-#{System.unique_integer([:positive])}")

    on_exit(fn ->
      Remote.turn_off()
      File.rm_rf(dir)
    end)

    start_supervised!({Relay.Store, dir: dir})
    start_supervised!({Relay.Admission.Open, []})

    start_supervised!(
      {Relay.Server,
       public_port: @public,
       tunnel_port: @tunnel,
       domain: "localhost",
       admission:
         if(ctx[:granted],
           do: {Relay.Admission.Granted, []},
           else: {Relay.Admission.Open, []}
         ),
       recheck_ms: 60_000,
       ports: 4100..4199,
       ports_port: 4996,
       dir: Path.join(dir, "relay"),
       ip: {127, 0, 0, 1}}
    )

    :ok
  end

  defp signed_in(role) do
    {_person, _device, secret} =
      TestSession.device("Remote #{System.unique_integer([:positive])}", role)

    Plug.Test.init_test_session(build_conn(), %{"device" => secret})
  end

  test "an owner names the server, turns it on, sees its address, and turns it off" do
    owner = signed_in("owner")
    {:ok, view, html} = live(owner, "/remote")
    assert html =~ "loopyard.link:4444"
    assert has_element?(view, "#remote-on")

    # A name that is not one is said so, and nothing is started.
    html =
      view
      |> form("#remote-form", %{"name" => "My Studio", "relay" => "127.0.0.1:#{@tunnel}"})
      |> render_submit()

    assert html =~ "lower-case"
    assert has_element?(view, "#remote-on")
    assert Remote.status() == nil

    view
    |> form("#remote-form", %{
      "name" => "studio",
      "relay" => "127.0.0.1:#{@tunnel}",
      "key" => Relay.Server.pin()
    })
    |> render_submit()

    eventually(fn -> Remote.origin() end, "attaching to the relay")

    eventually(
      fn -> has_element?(view, "#remote-relay-said", "Relay on") end,
      "the page saying it is on"
    )

    # The page is how this device connects and the switch. The relay's
    # address is not shown to be opened in a browser, where it is only a
    # warning; adding a device is its own page's job, not this one's.
    refute has_element?(view, "#remote-origin")
    refute render(view) =~ "loopyard://"
    refute has_element?(view, ~s(a[href="/devices/new"]))
    assert has_element?(view, "#remote-said", "Direct")
    assert has_element?(view, "#remote-way-direct")
    refute render(view) =~ "Connect a phone"
    assert has_element?(view, "#remote-turn-off button")

    # Add a device gives the app the relay's address, which works anywhere.
    link = "loopyard://connect?url=https%3A%2F%2Fstudio.localhost%3A#{@public}"
    {:ok, add, _html} = live(signed_in("owner"), "/devices/new")
    assert has_element?(add, ~s(#add-app-qr[data-link^="#{link}"] svg))
    assert has_element?(add, ~s(button#add-app-copy[data-text^="#{link}"]))
    refute has_element?(add, "#add-local")

    # In the app: how this device is reaching it, and the say over that.
    # An app that does not say it knows of the choice is not offered it.
    app =
      signed_in("owner")
      |> Plug.Conn.put_req_header("user-agent", "Mozilla/5.0 (iPhone) LoopyardShell/66")

    {:ok, in_app, _html} = live(app, "/remote")
    assert has_element?(in_app, "#remote-said", "Direct")
    refute has_element?(in_app, "#remote-route")
    refute has_element?(view, "#remote-route")

    {:ok, in_app, _html} =
      live(Plug.Test.put_req_cookie(app, "_loopyard_route", "relay"), "/remote")

    assert has_element?(
             in_app,
             ~s|a#remote-route-relay[aria-current="true"][href^="loopyard://route?mode=relay&page="]|
           )

    assert has_element?(in_app, ~s|a#remote-route-auto[href^="loopyard://route?mode=auto&page="]|)
    refute has_element?(in_app, ~s|a#remote-route-auto[aria-current]|)

    # Direct only: never the relay, and the page says what that means away.
    {:ok, in_app, _html} =
      live(Plug.Test.put_req_cookie(app, "_loopyard_route", "direct"), "/remote")

    assert has_element?(
             in_app,
             ~s|a#remote-route-direct[aria-current="true"][href^="loopyard://route?mode=direct&page="]|
           )

    assert has_element?(in_app, "#remote-route-said", "cannot connect")

    # The app opening the relay's address shows a code and waits; Add a
    # device, open where someone is signed in, shows the same code beside
    # Allow, and allowing it signs the app in.
    {:ok, waiting, _html} =
      live(
        Plug.Conn.put_req_header(
          build_conn(),
          "user-agent",
          "Mozilla/5.0 (iPhone) LoopyardShell/66"
        ),
        "https://studio.localhost:#{@public}/welcome"
      )

    assert render(waiting) =~ "Through the relay"
    html = waiting |> element("#welcome-start") |> render_click()
    [_, shown] = Regex.run(~r/aria-label="Code (\d{3} \d{3})"/, html)
    digits = String.replace(shown, " ", "")
    eventually(fn -> has_element?(add, "#asking-0") end, "the page showing the code")
    send(add.pid, {:asking_ready, digits})
    add |> element("#asking-0-allow") |> render_click()
    assert has_element?(add, "#add-done")
    eventually(fn -> render(waiting) =~ "welcome-paired" end, "the app signing in")

    # A browser at the relay's address cannot check this Loopyard's key: it
    # is told to use the app, and nothing is asked of anyone.
    safari = "Mozilla/5.0 (Macintosh) Version/18.0 Safari/605.1.15"

    {:ok, browser, _html} =
      live(
        Plug.Conn.put_req_header(build_conn(), "user-agent", safari),
        "https://studio.localhost:#{@public}/welcome"
      )

    assert has_element?(browser, "#welcome-browser")
    refute render(browser) =~ ~r/aria-label="Code/

    # It offers the way into the app: the address alone, never the key,
    # since this page came past a certificate warning.
    open = "loopyard://open?url=" <> URI.encode_www_form("https://studio.localhost:#{@public}/")
    assert has_element?(browser, ~s(a#welcome-open[href="#{open}"]))
    assert has_element?(browser, ~s(#welcome-open-qr[data-link="#{open}"] svg))
    assert has_element?(browser, ~s(a#welcome-get[href="https://loopyard.ai/apps"]))
    refute render(browser) =~ "key="
    refute render(browser) =~ "sha256"
    refute has_element?(add, ~s([id^="asking-"]))

    # Nor does any link sign a browser in there.
    invite = Loopyard.Links.mint("person", %{}, 600_000)

    joined =
      build_conn(:get, "https://studio.localhost:#{@public}/join/#{invite}")
      |> Plug.Conn.put_req_header("user-agent", safari)
      |> get("https://studio.localhost:#{@public}/join/#{invite}")

    assert redirected_to(joined) == "/welcome"

    # A browser at this computer's own address is not shown there either:
    # its code is typed.
    {:ok, local, _html} = live(build_conn(), "/welcome")
    html = local |> element("#welcome-start") |> render_click()
    [_, other] = Regex.run(~r/aria-label="Code (\d{3} \d{3})"/, html)
    refute render(add) =~ ~s(aria-label="Code #{other}")

    # The app's code offers the relay's address first; a browser's links do
    # not, since the relay carries no browser.
    assert [{"https://studio.localhost:4993", "Anywhere"} | _] = Loopyard.Connect.addresses()
    refute Enum.any?(Loopyard.Connect.browser_addresses(), &(elem(&1, 1) == "Anywhere"))

    # A dev server's port is the same name at the port's number, when the
    # relay carries that port: for the app, which knows the server by its
    # key. A browser is offered nothing there while browsers are off.
    assert Loopyard.Remote.ports() == 4100..4199

    for {listen, there} <- [{4100, "https://studio.localhost:4100"}, {4200, nil}] do
      assert Loopyard.Ports.reach("studio.localhost", listen, true) == there
      assert Loopyard.Ports.reach("studio.localhost", listen, false) == nil
    end

    assert Loopyard.Ports.reach("10.0.1.20", 4100) == "https://10.0.1.20:4100"

    # Web browsers through the relay: off until the owner says, and the
    # door stays shut meanwhile. The name to ask for is only offered at
    # the page's other address.
    assert has_element?(view, "#remote-browser-said", "Off.")
    assert has_element?(view, "#remote-browser-on", "Turn on")
    refute has_element?(view, "#remote-browser-form input[name=name]")
    {:ok, trying, _html} = live(signed_in("owner"), "/remote/browser")

    assert has_element?(
             trying,
             ~s|#remote-browser-form input[name=name][value="studio.localhost"]|
           )

    refute Loopyard.Remote.browsers?()

    # Settings says so too.
    {:ok, _settings, html} = live(signed_in("owner"), "/settings")
    assert html =~ "Remote access"

    # Through the relay, turning it off cuts off whoever does it: the page
    # says so, and it takes typing the word.
    {:ok, away, _html} = live(signed_in("owner"), "https://studio.localhost:#{@public}/remote")
    away |> element("#remote-off-button") |> render_click()
    assert has_element?(away, "#remote-said", "Through the relay")
    refute has_element?(away, "#remote-way-direct")
    assert has_element?(view, "#remote-said", "Direct")
    assert has_element?(away, "#remote-off-here")
    assert has_element?(away, "#remote-off-sure[disabled]")
    away |> form("#remote-off-confirm", %{"word" => "disconnect"}) |> render_change()
    refute has_element?(away, "#remote-off-sure[disabled]")
    # The word is checked where it counts, not only by the button.
    render_submit(away, "off-confirmed", %{"word" => "nope"})
    assert Remote.status() != nil

    # On and in use: turning it off is asked about, and can be backed out of.
    view |> element("#remote-off-button") |> render_click()
    assert Remote.status() != nil
    assert has_element?(view, "#remote-off-confirm")
    view |> element("#remote-keep") |> render_click()
    assert Remote.status() != nil
    refute has_element?(view, "#remote-off-confirm")

    view |> element("#remote-off-button") |> render_click()
    view |> form("#remote-off-confirm") |> render_submit()
    assert Remote.status() == nil
    assert has_element?(view, "#remote-on")
  end

  test "asking for no name, the relay gives one, and the page shows the address" do
    {:ok, view, _html} = live(signed_in("owner"), "/remote")

    view
    |> form("#remote-form", %{"relay" => "127.0.0.1:#{@tunnel}", "key" => Relay.Server.pin()})
    |> render_submit()

    origin = eventually(fn -> Remote.origin() end, "attaching to the relay")
    "https://" <> rest = origin
    [name | _] = String.split(rest, ".")
    assert Relay.Names.made?(name)

    eventually(
      fn -> has_element?(view, "#remote-relay-said", "Relay on") end,
      "the page saying it is on"
    )

    {:ok, add, _html} = live(signed_in("owner"), "/devices/new")
    assert add |> element("#add-app-qr") |> render() =~ name
    assert %{"name" => ""} = Loopyard.Settings.get("remote")
  end

  @tag granted: true
  test "a relay that has not let this server in says so, with the key to send, and lets it in later" do
    {:ok, view, _html} = live(signed_in("owner"), "/remote")

    view
    |> form("#remote-form", %{"relay" => "127.0.0.1:#{@tunnel}", "key" => Relay.Server.pin()})
    |> render_submit()

    eventually(fn -> has_element?(view, "#remote-key") end, "the page saying it waits")
    assert render(view) =~ "Waiting for a place on the relay"
    assert render(view) =~ Loopyard.ServerKey.pin()

    # Let in at the relay: it attaches by itself.
    :ok =
      Relay.Granted.grant(Loopyard.ServerKey.pin())

    eventually(fn -> Remote.origin() end, "attaching once let in", 1_200)

    eventually(
      fn -> has_element?(view, "#remote-relay-said", "Relay on") end,
      "the page saying it is on"
    )
  end

  describe "Loopyard's own relay, which is a subscription" do
    setup do
      # The relay in this VM stands in for Loopyard's own.
      # And a shop in this VM for Loopyard's: it takes a receipt made of
      # a's, refuses any other, and notes what it was asked.
      test = self()

      shop = fn conn, _opts ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        asked = Jason.decode!(body)
        send(test, {:shop, conn.request_path, asked})

        if asked["receipt"] =~ ~r/\Aa+\z/,
          do: Plug.Conn.send_resp(conn, 200, ~s({"active":true,"until":1})),
          else: Plug.Conn.send_resp(conn, 422, ~s({"error":"That subscription was refunded."}))
      end

      start_supervised!({Bandit, plug: shop, port: @shop, ip: {127, 0, 0, 1}, startup_log: false})

      Application.put_env(:loopyard, :gateway, %{
        relay: "127.0.0.1:#{@tunnel}",
        key: Relay.Server.pin(),
        shop: "http://127.0.0.1:#{@shop}"
      })

      on_exit(fn ->
        Application.delete_env(:loopyard, :gateway)
        Loopyard.Settings.put("remote_receipt", nil)
      end)
    end

    @plans [
      %{
        "id" => "ai.loopyard.app.remote.monthly",
        "price" => "$4.99",
        "period" => %{"unit" => "month", "count" => 1},
        "intro" => %{
          "kind" => "free_trial",
          "period" => %{"unit" => "week", "count" => 1},
          "price" => "Free"
        }
      },
      %{
        "id" => "ai.loopyard.app.remote.yearly",
        "price" => "$49.99",
        "period" => %{"unit" => "year", "count" => 1},
        "intro" => nil
      },
      %{"id" => "something.else", "price" => "$1", "period" => nil}
    ]

    @tag granted: true
    test "not let in, the app offers what the App Store sells, in its words" do
      {:ok, view, _html} = live(signed_in("owner"), "/remote")
      view |> form("#remote-form", %{}) |> render_submit()

      eventually(
        fn -> render(view) =~ "Remote access is a subscription" end,
        "the page saying it is a subscription"
      )

      assert render(view) =~ "Remote access is a subscription"
      # Nothing is offered until the app has said what there is.
      refute has_element?(view, "#remote-plans")

      html = view |> element("#remote-store") |> render_hook("store", %{"plans" => @plans})
      assert html =~ "Free for a week, then:"
      assert html =~ "$4.99 a month" and html =~ "$49.99 a year"
      refute html =~ "something.else"
      assert html =~ "renews at the same price until cancelled"

      # Pressed: the app is asked to buy that plan, and no other id.
      view |> element("#remote-buy-ai\\.loopyard\\.app\\.remote\\.yearly") |> render_click()
      assert_push_event(view, "buy", %{id: "ai.loopyard.app.remote.yearly"})
      assert has_element?(view, "#remote-checking", "Waiting for the App Store")

      html = view |> element("#remote-store") |> render_hook("bought", %{"status" => "cancelled"})
      assert html =~ "Nothing was bought."

      # What Apple signed goes to Loopyard's shop with this server's key,
      # which is what judges it. Refused, the shop's own sentence is shown.
      view
      |> element("#remote-store")
      |> render_hook("receipt", %{"receipt" => String.duplicate("b", 300)})

      assert_receive {:shop, "/commerce/apple/receipts", %{"pin" => pin}}, 5_000
      assert pin == Loopyard.ServerKey.pin()

      eventually(
        fn -> render(view) =~ "That subscription was refunded." end,
        "the shop's refusal"
      )

      refute Remote.subscribed?()

      # Accepted, it is kept, and the relay is tried again at once.
      receipt = String.duplicate("a", 300)
      view |> element("#remote-store") |> render_hook("receipt", %{"receipt" => receipt})
      eventually(fn -> Remote.subscribed?() end, "the receipt kept")
      assert Loopyard.Settings.get("remote_receipt") == receipt
    end

    @tag granted: true
    test "in a browser it says where it is bought, and only an owner's receipt is kept" do
      {:ok, view, _html} = live(signed_in("owner"), "/remote")
      view |> form("#remote-form", %{}) |> render_submit()

      eventually(
        fn -> render(view) =~ "Remote access is a subscription" end,
        "the page saying it is a subscription"
      )

      html = view |> element("#remote-store") |> render_hook("store", %{})
      assert html =~ "bought in the Loopyard app"
      refute has_element?(view, "#remote-plans")

      {:ok, member, _html} = live(signed_in("member"), "/remote")
      refute has_element?(member, "#remote-store")
      render_hook(member, "receipt", %{"receipt" => String.duplicate("a", 300)})
      refute_receive {:shop, _, _}, 300
      assert Loopyard.Settings.get("remote_receipt") == nil
    end
  end

  test "a relay that cannot be reached is said so, and can be left" do
    {:ok, view, _html} = live(signed_in("owner"), "/remote")

    view
    |> form("#remote-form", %{"name" => "studio", "relay" => "127.0.0.1:1"})
    |> render_submit()

    eventually(fn -> has_element?(view, "#remote-error") end, "the page saying why not")
    assert render(view) =~ "The relay is not answering"

    view |> element("#remote-off-button") |> render_click()
    assert has_element?(view, "#remote-on")
  end

  test "someone who is not an owner cannot change it" do
    {:ok, view, html} = live(signed_in("member"), "/remote")
    assert html =~ "Only an owner"
    refute has_element?(view, "#remote-on")
    render_hook(view, "on", %{"name" => "studio", "relay" => "127.0.0.1:#{@tunnel}"})
    assert Remote.status() == nil
  end
end
