defmodule LoopyardWeb.RemoteBuyTest do
  # Turning remote access on with Loopyard's relay, and the page of its own
  # that says what a subscription gets and buys one. The relay is not
  # needed: this server is set to it, and told what the relay said, as its
  # client would tell it. The shop is a stand-in in this VM, and the store
  # is the hook's events, pushed as the app's bridge would.
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Loopyard.{Remote, Settings, TestSession}
  alias Loopyard.Remote.Shop

  @endpoint LoopyardWeb.Endpoint
  @shop 4997
  @until 1_800_000_000_000
  @monthly "ai.loopyard.app.remote.monthly"
  @yearly "ai.loopyard.app.remote.yearly"

  setup do
    test = self()

    # Answers by the first receipt's first letter: what each test is about.
    shop = fn conn, _opts ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      asked = Jason.decode!(body)
      send(test, {:shop, asked})

      {status, answer} = answer(asked)

      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(status, Jason.encode!(answer))
    end

    start_supervised!({Bandit, plug: shop, port: @shop, ip: {127, 0, 0, 1}, startup_log: false})

    Application.put_env(:loopyard, :gateway, %{
      relay: "127.0.0.1:1",
      key: nil,
      shop: "http://127.0.0.1:#{@shop}"
    })

    on_exit(fn ->
      Remote.turn_off()
      # What `relay_says` set, which turning off leaves when nothing was attached.
      :sys.replace_state(Remote, &%{&1 | config: nil, status: nil})
      Application.delete_env(:loopyard, :gateway)
      Settings.put("remote_place", nil)
    end)

    :ok
  end

  defp answer(%{"receipts" => receipts}) do
    case receipts do
      # Bought, and it covers this server.
      ["h" <> _ | _] ->
        {200, %{place: %{product: @monthly, until: @until, for: "everyone"}, reason: nil}}

      # A subscription the shop will not let cover this one.
      ["n" <> _ | _] ->
        {200, %{place: nil, reason: "It already covers enough servers."}}

      ["s" <> _ | _] ->
        {429, %{error: "Too many tries at once."}}

      # Nothing shown: the server's own place, whoever bought it.
      _ ->
        {200, %{place: if(Shop.runs?(), do: Shop.place()), reason: nil}}
    end
  end

  defp receipt(letter), do: letter <> String.duplicate("a", 299)
  defp entry(id, letter), do: %{"id" => id, "receipt" => receipt(letter), "expires" => @until}

  # What the App Store says it sells, in its words (not real prices). The
  # free week is there only when this customer may still take it.
  defp products(intro? \\ true) do
    [
      %{
        "id" => @monthly,
        "name" => "Loopyard Pro (monthly)",
        "price" => "1 ¤",
        "period" => %{"unit" => "month", "count" => 1},
        "intro" =>
          if(intro?,
            do: %{
              "kind" => "free_trial",
              "period" => %{"unit" => "week", "count" => 1},
              "price" => "Free"
            }
          )
      },
      %{
        "id" => @yearly,
        "name" => "Loopyard Pro (yearly)",
        "price" => "10 ¤",
        "period" => %{"unit" => "year", "count" => 1},
        "intro" => nil
      }
    ]
  end

  defp signed_in(role \\ "owner", agent \\ nil), do: role |> person(agent) |> elem(1)

  defp person(role, agent) do
    {person, _device, secret} =
      TestSession.device("Buy #{System.unique_integer([:positive])}", role)

    conn = Plug.Test.init_test_session(build_conn(), %{"device" => secret})
    {person, if(agent, do: Plug.Conn.put_req_header(conn, "user-agent", agent), else: conn)}
  end

  @app "Mozilla/5.0 (iPhone) LoopyardShell/70"

  # On Loopyard's own relay, which has said what it said.
  defp relay_says(status) do
    :sys.replace_state(Remote, fn state ->
      %{state | config: [relay: {"127.0.0.1", 1}, name: "", relay_key: nil], status: status}
    end)

    Loopyard.broadcast("remote", :remote)
  end

  defp not_let_in, do: relay_says(%{up: false, error: "not let in", origin: nil})

  defp open(conn, path \\ "/remote") do
    {:ok, view, _html} = live(conn, path)
    view
  end

  defp sell(conn \\ signed_in("owner", @app)), do: open(conn, "/remote/subscription")

  # The app's bridge: what is sold, then the customer's subscriptions.
  defp store(view, entries, products \\ products()) do
    view |> element("#remote-store") |> render_hook("store", %{"products" => products})
    view |> element("#remote-store") |> render_hook("receipts", %{"receipts" => entries})
    assert_receive {:shop, asked}, 5_000
    asked
  end

  defp eventually(fun, tries \\ 100) do
    cond do
      fun.() -> true
      tries == 0 -> flunk("never happened")
      true -> Process.sleep(30) && eventually(fun, tries - 1)
    end
  end

  test "off: what it is and one way to turn it on; nothing to buy on this page" do
    view = open(signed_in("owner", @app))
    html = render(view)
    assert has_element?(view, "#remote-on", "Turn on remote access")
    refute html =~ "renews"
    refute has_element?(view, "#remote-store")
    refute has_element?(view, "#subscribe-plans")

    # Turned on, and the relay has no place for it: the page that says
    # what a subscription gets.
    view |> form("#remote-form") |> render_submit()
    not_let_in()
    assert_redirect(view, "/remote/subscription")
  end

  test "on, not paid: the one action leads to the subscription page, and back again" do
    not_let_in()
    view = open(signed_in("owner", @app))
    assert has_element?(view, "#remote-unpaid", "not on yet")
    refute render(view) =~ "renews"

    assert {:error, {:live_redirect, %{to: "/remote/subscription"}}} =
             view |> element("a#remote-on", "Turn on remote access") |> render_click()

    # Opening Remote access again does not send anyone away by itself.
    view = open(signed_in("owner", @app))
    assert has_element?(view, "#remote-unpaid")

    # The way back is Remote access.
    {:ok, _view, html} = live(signed_in("owner", @app), "/remote/subscription")
    assert html =~ ~s(href="/remote")
    assert html =~ "Remote access"
  end

  test "the page says what you get, in the person's terms, and none of the words it is not" do
    view = sell()
    html = render(view)
    name = LoopyardWeb.Flow.name()
    assert has_element?(view, "#subscribe-head", "Code with your agents from anywhere")
    assert html =~ "connects the Loopyard app to #{name} from any network"
    assert has_element?(view, "#remote-way")
    assert has_element?(view, "#subscribe-what", "covers everyone who uses #{name}")
    # Not brought here by the gate: no word about being away.
    refute has_element?(view, "#subscribe-away")

    for said <- [
          "Any network",
          "All your devices",
          "Nothing to set up",
          "cannot read it",
          "Cancel any time"
        ],
        do: assert(has_element?(view, "#subscribe-what", said))

    for word <- ~w(VPN vpn tunnel proxy), do: refute(html =~ word)
  end

  test "in a browser it is bought in the app: a way there, and no button that does nothing" do
    view = open(signed_in(), "/remote/subscription")
    refute has_element?(view, "#subscribe-in-app")

    view |> element("#remote-store") |> render_hook("store", %{})
    assert has_element?(view, "#subscribe-in-app", "Subscribe in the Loopyard app")
    assert has_element?(view, ~s(#subscribe-in-app a#subscribe-launch[href="/app/here"]))
    assert has_element?(view, "#subscribe-in-app a#subscribe-app-store")
    refute has_element?(view, "#subscribe-in-app button")
    refute has_element?(view, "#subscribe-plans")
    refute has_element?(view, "#subscribe-restore")
    refute_receive {:shop, _}, 200
  end

  test "an app with no store says so, and offers no way to buy here" do
    view = sell()
    view |> element("#remote-store") |> render_hook("store", %{})
    assert has_element?(view, "#subscribe-in-app", "This copy of the app cannot buy")
    refute has_element?(view, "#subscribe-launch")
    refute has_element?(view, "#subscribe-plans")
  end

  test "nothing bought: the two plans in the App Store's words, one way to subscribe" do
    view = sell()
    asked = store(view, [])
    # Asked all the same: the shop says whether this server has a place.
    assert asked == %{"pin" => Loopyard.ServerKey.pin(), "receipts" => []}
    eventually(fn -> has_element?(view, "#subscribe-plans") end)

    monthly = "#subscribe-plan-ai\\.loopyard\\.app\\.remote\\.monthly"
    yearly = "#subscribe-plan-ai\\.loopyard\\.app\\.remote\\.yearly"
    assert has_element?(view, monthly, "Loopyard Pro (monthly)")
    assert has_element?(view, monthly, "Free for a week, then 1 ¤ a month")
    assert has_element?(view, yearly, "10 ¤ a year")
    refute has_element?(view, yearly, "Free")
    assert has_element?(view, "#{monthly} input[checked]")

    # One primary action on the whole page.
    assert view
           |> element("#subscribe-offer")
           |> render()
           |> String.split("bg-brand-iris text-white")
           |> length() == 2

    assert has_element?(view, "#subscribe-buy", "Subscribe")
    # How it renews, right under the button; the rest below.
    assert has_element?(view, "#subscribe-renews", "Renews every month until you cancel it")
    assert has_element?(view, "#subscribe-small", "until you cancel it")
    assert has_element?(view, ~s(#subscribe-small a[href="https://loopyard.ai/terms"]))
    assert has_element?(view, ~s(#subscribe-small a[href="https://loopyard.ai/privacy"]))
    assert has_element?(view, "#subscribe-restore")

    # The other, chosen: the sheet is the system's, named for it.
    view |> form("#subscribe-form", %{"plan" => @yearly}) |> render_change()
    assert has_element?(view, "#{yearly} input[checked]")
    assert has_element?(view, "#subscribe-buy", "Subscribe")
    view |> form("#subscribe-form") |> render_submit()
    assert_push_event(view, "buy", pushed)
    assert pushed == %{id: @yearly}
    assert has_element?(view, "#subscribe-waiting", "Subscribe in the App Store")
    assert has_element?(view, "#subscribe-buy[disabled]")

    view |> element("#remote-store") |> render_hook("bought", %{"status" => "cancelled"})
    assert has_element?(view, "#subscribe-bought", "Nothing was bought.")
    refute has_element?(view, "#subscribe-waiting")

    # Restored with nothing to restore: said so.
    view |> element("#subscribe-restore") |> render_click()
    assert_push_event(view, "restore", %{})

    view
    |> element("#remote-store")
    |> render_hook("receipts", %{"receipts" => [], "restored" => true})

    assert_receive {:shop, _}, 5_000
    eventually(fn -> has_element?(view, "#subscribe-bought", "nothing to restore") end)
  end

  test "no free week for someone who had one: the plain price, and Subscribe" do
    view = sell()
    store(view, [], products(false))
    eventually(fn -> has_element?(view, "#subscribe-plans") end)
    refute render(view) =~ "Free"
    assert has_element?(view, "#subscribe-buy", "Subscribe")
  end

  test "the App Store sells nothing here: a sentence, and no button" do
    view = sell()
    store(view, [], [])
    eventually(fn -> has_element?(view, "#subscribe-none") end)
    refute has_element?(view, "#subscribe-plans")
    refute has_element?(view, "#subscribe-buy")
  end

  test "bought: back on Remote access, on, with the address, for everyone here" do
    conn = signed_in("owner", @app)
    view = sell(conn)
    store(view, [])
    eventually(fn -> has_element?(view, "#subscribe-plans") end)
    view |> form("#subscribe-form") |> render_submit()
    assert_push_event(view, "buy", %{id: @monthly})

    # The bridge hands the new receipt with the rest.
    view
    |> element("#remote-store")
    |> render_hook("receipts", %{"receipts" => [entry(@monthly, "h")]})

    assert_receive {:shop, %{"receipts" => [_]}}, 5_000
    assert_redirect(view, "/remote", 5_000)
    # Kept as the server's.
    assert Shop.place() == %{product: @monthly, until: @until}
    # Turned on, if it was not already: this is an owner.
    assert Remote.gateway?(Remote.config())

    # The relay lets it in (here: said so, with the real attempt stopped).
    Remote.turn_off()
    relay_says(%{up: true, origin: "https://studio.loopyard.link", error: nil})
    view = open(conn)
    assert has_element?(view, "#remote-address", "studio.loopyard.link")
    assert has_element?(view, "#remote-paid", "On for everyone who uses")
    refute has_element?(view, "#remote-on")
    refute has_element?(view, "#remote-subscribe")
    store(view, [entry(@monthly, "h")])
    eventually(fn -> has_element?(view, "#remote-manage") end)
    view |> element("#remote-manage") |> render_click()
    assert_push_event(view, "manage", %{})

    # Already paid: the subscription page goes back.
    assert {:error, {:live_redirect, %{to: "/remote"}}} = live(conn, "/remote/subscription")

    # Someone else on the same Loopyard is covered by it: nothing to buy,
    # and nothing of theirs to manage.
    member = signed_in("member", @app)
    view = open(member)
    store(view, [])
    assert has_element?(view, "#remote-paid", "On for everyone who uses")
    refute has_element?(view, "#remote-subscribe")
    refute has_element?(view, "#remote-manage")
    assert {:error, {:live_redirect, %{to: "/remote"}}} = live(member, "/remote/subscription")
  end

  test "a member may subscribe for the server, and turns nothing on" do
    conn = signed_in("member", @app)
    view = sell(conn)
    store(view, [entry(@monthly, "h")])
    assert_redirect(view, "/remote", 5_000)
    assert Shop.runs?()
    assert Remote.config() == nil
  end

  test "a subscription the shop will not let cover this server: its reason, and Manage" do
    view = sell()
    store(view, [entry(@monthly, "n")])
    eventually(fn -> has_element?(view, "#subscribe-said") end)
    assert has_element?(view, "#subscribe-said", "It already covers enough servers.")
    refute has_element?(view, "#subscribe-plans")
    assert has_element?(view, "#subscribe-manage")
  end

  test "the shop slowing down or not reached: its sentence, and that it is tried again" do
    view = sell()
    store(view, [entry(@monthly, "s")])
    eventually(fn -> has_element?(view, "#subscribe-said") end)
    assert has_element?(view, "#subscribe-said", "Too many tries at once.")
    assert has_element?(view, "#subscribe-said", "tried again when this page is opened")
    refute has_element?(view, "#subscribe-plans")

    Application.put_env(:loopyard, :gateway, %{
      relay: "127.0.0.1:1",
      key: nil,
      shop: "http://127.0.0.1:1"
    })

    view = sell()
    view |> element("#remote-store") |> render_hook("receipts", %{"receipts" => []})
    eventually(fn -> has_element?(view, "#subscribe-said", "could not be reached") end)
  end

  test "one that ended says when, and the way to get it again" do
    Settings.put("remote_place", %{"product" => @monthly, "until" => 1_700_000_000_000})
    relay_says(%{up: true, origin: "https://studio.loopyard.link", error: nil})
    view = open(signed_in("member", @app))
    assert has_element?(view, "#remote-paid", "Ended on 14 Nov 2023")

    assert has_element?(
             view,
             ~s(a#remote-subscribe[href="/remote/subscription"]),
             "Get Loopyard Pro"
           )
  end

  test "a place the operator gave: nothing to buy for anyone" do
    Settings.put("remote_place", %{"product" => nil, "until" => @until})

    assert {:error, {:live_redirect, %{to: "/remote"}}} =
             live(signed_in("member"), "/remote/subscription")

    relay_says(%{up: true, origin: "https://studio.loopyard.link", error: nil})
    view = open(signed_in("member"))
    assert has_element?(view, "#remote-paid", "Given to everyone")
    refute has_element?(view, "#remote-subscribe")
  end
end
