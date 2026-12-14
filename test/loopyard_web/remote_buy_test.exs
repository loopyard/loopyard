defmodule LoopyardWeb.RemoteBuyTest do
  # The purchase part of Remote access, on Loopyard's own relay. The relay
  # is not needed: this server is set to it, and told what the relay said,
  # as its client would tell it. The shop is a stand-in in this VM, and the
  # store is the hook's events, pushed as the app's bridge would.
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Loopyard.{Remote, Settings, TestSession}

  @endpoint LoopyardWeb.Endpoint
  @shop 4997
  @until 1_800_000_000_000
  @shown "15 Jan 2027"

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
      Application.delete_env(:loopyard, :gateway)
      Settings.put("remote_place", nil)
    end)

    :ok
  end

  defp held(product, state, extra \\ %{}),
    do: Map.merge(%{product: product, state: state, until: @until, reason: nil}, extra)

  defp answer(%{"move" => "ai.loopyard.app.remote.yearly"}),
    do:
      {200,
       %{
         place: %{product: "ai.loopyard.app.remote.yearly", until: @until},
         subscriptions: [held("ai.loopyard.app.remote.yearly", "here")]
       }}

  defp answer(%{"receipts" => receipts}) do
    case receipts do
      # Bought for this server, or already here.
      ["h" <> _ | _] ->
        {200,
         %{
           place: %{product: "ai.loopyard.app.remote.monthly", until: @until},
           subscriptions: [held("ai.loopyard.app.remote.monthly", "here")]
         }}

      # One paying for another server; a refunded one; one ended.
      ["e" <> _ | _] ->
        {200,
         %{
           place: nil,
           subscriptions: [
             held("ai.loopyard.app.remote.yearly", "elsewhere"),
             held("ai.loopyard.app.remote3.monthly", "refused", %{
               until: nil,
               reason: "That subscription was refunded."
             }),
             held("ai.loopyard.app.remote4.yearly", "ended", %{until: nil})
           ]
         }}

      # All five paying for other servers.
      ["f" <> _ | _] ->
        {200,
         %{
           place: nil,
           subscriptions:
             for({_slot, [monthly, _yearly]} <- Remote.slots(), do: held(monthly, "elsewhere"))
         }}

      ["s" <> _ | _] ->
        {429, %{error: "Too many tries at once."}}

      _ ->
        {200, %{place: nil, subscriptions: []}}
    end
  end

  defp receipt(letter), do: letter <> String.duplicate("a", 299)
  defp entry(id, letter), do: %{"id" => id, "receipt" => receipt(letter), "expires" => @until}

  # What the App Store says it sells, in its words (not real prices).
  defp products do
    for {slot, ids} <- Remote.slots(), id <- ids do
      yearly? = String.ends_with?(id, ".yearly")

      %{
        "id" => id,
        "name" => "Remote access #{slot}, #{if yearly?, do: "yearly", else: "monthly"}",
        "price" => if(yearly?, do: "10 ¤", else: "1 ¤"),
        "period" => %{"unit" => if(yearly?, do: "year", else: "month"), "count" => 1},
        "intro" =>
          if(slot == 1 and not yearly?,
            do: %{
              "kind" => "free_trial",
              "period" => %{"unit" => "week", "count" => 1},
              "price" => "Free"
            }
          )
      }
    end
  end

  defp signed_in(role \\ "owner", agent \\ nil) do
    {_person, _device, secret} =
      TestSession.device("Buy #{System.unique_integer([:positive])}", role)

    conn = Plug.Test.init_test_session(build_conn(), %{"device" => secret})
    if agent, do: Plug.Conn.put_req_header(conn, "user-agent", agent), else: conn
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

  defp open(conn \\ signed_in()) do
    {:ok, view, _html} = live(conn, "/remote")
    view
  end

  # The app's bridge: what is sold, then the customer's subscriptions.
  defp store(view, entries) do
    view |> element("#remote-store") |> render_hook("store", %{"products" => products()})
    view |> element("#remote-store") |> render_hook("receipts", %{"receipts" => entries})
    assert_receive {:shop, asked}, 5_000
    eventually(fn -> not has_element?(view, "#remote-checking") end)
    asked
  end

  defp eventually(fun, tries \\ 100) do
    cond do
      fun.() -> true
      tries == 0 -> flunk("never happened")
      true -> Process.sleep(30) && eventually(fun, tries - 1)
    end
  end

  test "in a browser it is bought in the app: a way there, and no button that does nothing" do
    not_let_in()
    view = open()
    assert render(view) =~ "Remote access is a subscription"
    assert render(view) =~ "One subscription is for one Loopyard server"
    refute has_element?(view, "#remote-in-app")

    html = view |> element("#remote-store") |> render_hook("store", %{})
    assert html =~ "bought in the Loopyard app"

    assert has_element?(
             view,
             ~s(#remote-in-app a#remote-launch[href="/app/here"]),
             "Launch the app"
           )

    assert has_element?(view, "#remote-in-app a#remote-app-store")
    refute has_element?(view, "#remote-offer")
    refute has_element?(view, "#remote-restore")
    refute has_element?(view, "#remote-in-app button")
    refute_receive {:shop, _}, 200
  end

  test "an app with no store says so, and offers no way to buy here" do
    not_let_in()
    view = open(signed_in("owner", @app))
    view |> element("#remote-store") |> render_hook("store", %{})
    assert has_element?(view, "#remote-in-app", "This copy of the app cannot buy")
    refute has_element?(view, "#remote-launch")
    refute has_element?(view, "#remote-offer")
  end

  test "nothing bought: the first slot in the App Store's words, bought for this server" do
    not_let_in()
    view = open(signed_in("owner", @app))
    asked = store(view, [])
    # Asked all the same: the shop says whether this server has a place.
    assert asked["receipts"] == [] and asked["pin"] == Loopyard.ServerKey.pin()

    monthly = "#remote-buy-ai\\.loopyard\\.app\\.remote\\.monthly"
    yearly = "#remote-buy-ai\\.loopyard\\.app\\.remote\\.yearly"
    assert has_element?(view, monthly, "Remote access 1, monthly")
    assert has_element?(view, monthly, "Free for a week, then 1 ¤ a month")
    assert has_element?(view, yearly, "10 ¤ a year")
    refute has_element?(view, yearly, "Free")
    # One primary action, and only the one slot.
    assert view
           |> element("#remote-buy")
           |> render()
           |> String.split("bg-brand-iris text-white")
           |> length() == 2

    refute view |> element("#remote-offer") |> render() =~ "remote2"
    assert has_element?(view, "#remote-restore")
    refute has_element?(view, "#remote-others")

    # The sheet is the system's: the product, and the token for this server.
    view |> element(yearly) |> render_click()
    assert_push_event(view, "buy", %{id: "ai.loopyard.app.remote.yearly", account: account})
    assert account == Remote.account()
    assert has_element?(view, "#remote-checking", "Waiting for the App Store")
    assert has_element?(view, "#{yearly}[disabled]")

    view |> element("#remote-store") |> render_hook("bought", %{"status" => "cancelled"})
    assert has_element?(view, "#remote-bought", "Nothing was bought.")
    refute has_element?(view, "#remote-checking")

    # Restored with nothing to restore: said so.
    view |> element("#remote-restore") |> render_click()
    assert_push_event(view, "restore", %{})

    view
    |> element("#remote-store")
    |> render_hook("receipts", %{"receipts" => [], "restored" => true})

    assert_receive {:shop, _}, 5_000
    eventually(fn -> has_element?(view, "#remote-bought", "no subscription to restore") end)
  end

  test "bought for this server, or already here: it is on, until when, and Manage" do
    not_let_in()
    view = open(signed_in("owner", @app))

    asked =
      store(view, [
        entry("ai.loopyard.app.remote.monthly", "h"),
        entry("ai.loopyard.app.remote2.yearly", "b")
      ])

    # Every one of them, together.
    assert asked["receipts"] == [receipt("h"), receipt("b")]
    refute Map.has_key?(asked, "move")

    eventually(fn -> has_element?(view, "#remote-place") end)
    assert has_element?(view, "#remote-place", "paid until #{@shown}")
    assert has_element?(view, "#remote-place-product", "Remote access 1, monthly, 1 ¤ a month")
    refute has_element?(view, "#remote-offer")
    view |> element("#remote-manage") |> render_click()
    assert_push_event(view, "manage", %{})

    # Kept for the next visit, and shown on Loopyard's relay once it is on.
    assert Remote.place() == %{product: "ai.loopyard.app.remote.monthly", until: @until}
    relay_says(%{up: true, origin: "https://studio.loopyard.link", error: nil})
    view = open(signed_in("owner", @app))
    assert has_element?(view, "#remote-subscription #remote-place", "paid until #{@shown}")
    # Before the store has said whose it is, no Manage that may do nothing.
    refute has_element?(view, "#remote-manage")

    # In a browser: shown, and changed in the app.
    view = open()
    view |> element("#remote-store") |> render_hook("store", %{})
    assert has_element?(view, "#remote-subscription", "Change or cancel it in the Loopyard app")
    refute has_element?(view, "#remote-manage")
    refute has_element?(view, "#remote-in-app")
  end

  test "one paying for another server: the next slot is offered, or it is moved here" do
    not_let_in()
    view = open(signed_in("owner", @app))
    store(view, [entry("ai.loopyard.app.remote.yearly", "e")])

    # Slot 1 is taken elsewhere; slots 3 and 4 refused or ended are free
    # again, but 2 is the next.
    assert has_element?(view, "#remote-buy-ai\\.loopyard\\.app\\.remote2\\.monthly")
    refute has_element?(view, "#remote-buy-ai\\.loopyard\\.app\\.remote\\.monthly")

    assert has_element?(
             view,
             "#remote-others",
             "You have one subscription in use for another server."
           )

    # Refused and ended: what the shop said, or that it ended.
    assert has_element?(view, "#remote-note-ai\\.loopyard\\.app\\.remote3\\.monthly", "refunded")
    assert has_element?(view, "#remote-note-ai\\.loopyard\\.app\\.remote4\\.yearly", "has ended")

    # Moving it is asked about, and can be backed out of.
    move = "#remote-move-ai\\.loopyard\\.app\\.remote\\.yearly"
    view |> element(move, "Use it for this server instead") |> render_click()
    assert has_element?(view, "#remote-move-confirm", "loses remote access")
    view |> element("#remote-move-keep") |> render_click()
    refute has_element?(view, "#remote-move-confirm")
    refute_receive {:shop, _}, 200

    view |> element(move) |> render_click()
    view |> element("#remote-move-sure") |> render_click()

    assert_receive {:shop, %{"move" => "ai.loopyard.app.remote.yearly", "receipts" => [_]}}, 5_000
    eventually(fn -> has_element?(view, "#remote-place", "paid until #{@shown}") end)
    assert has_element?(view, "#remote-manage")
  end

  test "all five in use elsewhere: said so, and who to write to for more" do
    not_let_in()
    view = open(signed_in("owner", @app))
    store(view, [entry("ai.loopyard.app.remote.monthly", "f")])

    assert has_element?(view, "#remote-full", "All five")
    assert has_element?(view, ~s(#remote-full a[href="mailto:support@loopyard.ai"]))
    refute has_element?(view, "#remote-offer")
    refute has_element?(view, "#remote-no-products")

    assert has_element?(
             view,
             "#remote-others",
             "You have 5 subscriptions in use for other servers."
           )

    assert has_element?(view, "#remote-move-ai\\.loopyard\\.app\\.remote5\\.monthly")
  end

  test "the shop slowing down or not reached: its sentence, and that it is tried again" do
    not_let_in()
    view = open(signed_in("owner", @app))
    store(view, [entry("ai.loopyard.app.remote.monthly", "s")])
    assert has_element?(view, "#remote-shop-said", "Too many tries at once.")
    assert has_element?(view, "#remote-shop-said", "tried again when this page is opened")
    refute has_element?(view, "#remote-offer")

    Application.put_env(:loopyard, :gateway, %{
      relay: "127.0.0.1:1",
      key: nil,
      shop: "http://127.0.0.1:1"
    })

    view = open(signed_in("owner", @app))
    view |> element("#remote-store") |> render_hook("receipts", %{"receipts" => []})
    eventually(fn -> has_element?(view, "#remote-shop-said", "could not be reached") end)
    assert has_element?(view, "#remote-shop-said", "tried again when this page is opened")
  end

  test "only an owner's page asks the store, and no one else's receipts go anywhere" do
    not_let_in()
    {:ok, member, _html} = live(signed_in("member"), "/remote")
    refute has_element?(member, "#remote-store")

    render_hook(member, "receipts", %{
      "receipts" => [entry("ai.loopyard.app.remote.monthly", "h")]
    })

    render_hook(member, "buy", %{"id" => "ai.loopyard.app.remote.monthly"})
    refute_receive {:shop, _}, 300
    assert Remote.place() == nil
  end
end
