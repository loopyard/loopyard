defmodule Loopyard.RemoteShopTest do
  # What this server knows of the subscription that pays for remote access:
  # the App Store's two ids, and handing every receipt to the shop, which
  # decides.
  # The shop is a stand-in in this VM.
  use ExUnit.Case, async: false

  alias Loopyard.{ServerKey, Settings}
  alias Loopyard.Remote.{Paid, Shop}

  @shop 4998

  test "one subscription, monthly or yearly: the two products the app is asked about" do
    assert Shop.products() == ["ai.loopyard.app.remote.monthly", "ai.loopyard.app.remote.yearly"]
    assert Shop.product?("ai.loopyard.app.remote.yearly")
    refute Shop.product?("ai.loopyard.app.remote2.monthly")
    refute Shop.product?("something.else")
    refute Shop.product?(nil)
  end

  describe "the shop" do
    setup do
      test = self()

      # Answers by the first receipt's first letter: h the person's own
      # place here, n no place with the shop's reason, s slow down, x a
      # sentence it will not take; none, a place for everyone.
      shop = fn conn, _opts ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        asked = Jason.decode!(body)
        send(test, {:shop, conn.request_path, asked})

        {status, answer} =
          case asked["receipts"] do
            ["h" <> _ | _] ->
              {200,
               %{
                 place: %{
                   product: "ai.loopyard.app.remote.monthly",
                   until: 1_800_000_000_000,
                   for: "subscriber"
                 },
                 reason: nil
               }}

            ["n" <> _ | _] ->
              {200, %{place: nil, reason: "That subscription already covers enough servers."}}

            ["s" <> _ | _] ->
              {429, %{error: "Too many tries."}}

            ["x" <> _ | _] ->
              {422, %{error: "That is not a receipt we know."}}

            [] ->
              {200, %{place: %{product: nil, until: 1_800_000_000_000, for: "everyone"}}}

            _ ->
              {200, %{place: nil, reason: nil}}
          end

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
        Application.delete_env(:loopyard, :gateway)
        Settings.put("remote_place", nil)
        Settings.put("remote_paid", nil)
      end)
    end

    defp receipt(letter), do: letter <> String.duplicate("a", 299)

    test "every receipt goes with this server's pin; the person's own place is kept on them" do
      refute Shop.heard?()
      assert {:ok, said} = Shop.subscribed([receipt("h"), receipt("b")], "p1")

      assert_receive {:shop, "/commerce/apple/receipts", asked}
      assert asked == %{"pin" => ServerKey.pin(), "receipts" => [receipt("h"), receipt("b")]}

      place = %{product: "ai.loopyard.app.remote.monthly", until: 1_800_000_000_000}
      assert said == %{place: Map.put(place, :for, :subscriber), reason: nil}

      # On the person, by id; the server's half for showing; no receipt.
      assert Paid.get("p1") == place
      assert Paid.now?("p1")
      assert Paid.get("p2") == nil
      assert Shop.heard?()
      refute Shop.everyone?()
      refute Settings.all() |> Jason.encode!() =~ receipt("h")
    end

    test "no place for the person's receipts: the shop's reason, and they are not paid" do
      Paid.put("p1", "ai.loopyard.app.remote.yearly", 1_800_000_000_000)

      assert {:ok, %{place: nil, reason: "That subscription already covers enough servers."}} =
               Shop.subscribed([receipt("n")], "p1")

      assert Paid.get("p1") == nil
      assert Shop.place() == nil
      assert Shop.heard?()
    end

    test "a place for everyone: every person here is covered, whoever asked" do
      Paid.put("p1", "ai.loopyard.app.remote.yearly", 1_800_000_000_000)
      assert {:ok, %{place: %{for: :everyone, product: nil}}} = Shop.subscribed([], "p2")
      assert_receive {:shop, _, %{"receipts" => []}}
      assert Shop.everyone?()
      # Whoever asked is not made to have paid, and no one else is touched.
      assert Paid.get("p2") == nil
      assert Paid.now?("p1")
    end

    test "refused, slowed down, or not reached: a sentence" do
      assert {:error, "That is not a receipt we know."} = Shop.subscribed([receipt("x")])
      assert {:error, text} = Shop.subscribed([receipt("s")])
      assert text =~ "Too many tries."
      assert text =~ "tried again when this page is opened"

      Application.put_env(:loopyard, :gateway, %{relay: "127.0.0.1:1", shop: "http://127.0.0.1:1"})

      assert {:error, text} = Shop.subscribed([receipt("h")], "p1")
      assert text =~ "could not be reached"
      # Not heard: nothing kept, nobody's paid changed.
      refute Shop.heard?()
      assert text =~ "tried again when this page is opened"
    end

    test "what is not a receipt never leaves" do
      assert {:error, _} = Shop.subscribed(["short"])
      assert {:error, _} = Shop.subscribed(List.duplicate(receipt("h"), 5))
      refute_receive {:shop, _, _}, 200
    end
  end
end
