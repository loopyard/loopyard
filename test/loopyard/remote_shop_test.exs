defmodule Loopyard.RemoteShopTest do
  # What this server knows of the subscription that pays for remote access:
  # the App Store's two ids, and handing every receipt to the shop, which
  # decides.
  # The shop is a stand-in in this VM.
  use ExUnit.Case, async: false

  alias Loopyard.{ServerKey, Settings}
  alias Loopyard.Remote.{Renewal, Shop}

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

      # Answers by the first receipt's first letter: h a subscription
      # that covers this server, n no place with the shop's reason, s slow down, x a
      # sentence it will not take; none, one the operator gave.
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
                   for: "everyone"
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
      end)
    end

    defp receipt(letter), do: letter <> String.duplicate("a", 299)

    test "every receipt goes with this server's pin; the place is the server's" do
      refute Shop.heard?()
      # Never heard from: open.
      assert Shop.covered?()
      assert {:ok, said} = Shop.subscribed([receipt("h"), receipt("b")])

      assert_receive {:shop, "/commerce/apple/receipts", asked}
      assert asked == %{"pin" => ServerKey.pin(), "receipts" => [receipt("h"), receipt("b")]}

      place = %{product: "ai.loopyard.app.remote.monthly", until: 1_800_000_000_000}
      assert said == %{place: place, reason: nil}
      assert Shop.place() == place
      assert Shop.runs?() and Shop.covered?()
      refute Settings.all() |> Jason.encode!() =~ receipt("h")
    end

    test "no place: the shop's reason, and this server is not covered" do
      assert {:ok, %{place: nil, reason: "That subscription already covers enough servers."}} =
               Shop.subscribed([receipt("n")])

      assert Shop.place() == nil
      assert Shop.heard?()
      refute Shop.covered?()
    end

    test "asked by itself, with no receipts: a renewal, or a place given, is heard" do
      Settings.put("remote_place", %{"product" => nil, "until" => 1})
      refute Shop.covered?()
      assert {:ok, %{place: %{product: nil}}} = Shop.look()
      assert_receive {:shop, _, %{"receipts" => []}}
      assert Shop.covered?()
    end

    test "a place kept before Loopyard Pro, a subscriber's, is the server's now" do
      Settings.put("remote_place", %{
        "product" => "ai.loopyard.app.remote.yearly",
        "until" => 1_800_000_000_000,
        "for" => "subscriber"
      })

      assert Shop.covered?()
    end

    test "the renewal looks soon after starting and again, on Loopyard's relay only" do
      start_supervised!({Renewal, soon: 1, every: 40})
      refute_receive {:shop, _, _}, 150

      on_relay(%{up: true, origin: nil, error: nil})
      assert_receive {:shop, _, %{"receipts" => []}}, 2_000
      assert_receive {:shop, _, %{"receipts" => []}}, 2_000
    end

    test "turned away by the relay though the place runs: looked at once, then rested" do
      Settings.put("remote_place", %{"product" => nil, "until" => 1_800_000_000_000})
      start_supervised!({Renewal, soon: 3_600_000})
      on_relay(%{up: false, origin: nil, error: "not let in"})
      assert_receive {:shop, _, %{"receipts" => []}}, 2_000
      Loopyard.broadcast("remote", :remote)
      refute_receive {:shop, _, _}, 200
    end

    # On Loopyard's own relay, which has said what it said.
    defp on_relay(status) do
      on_exit(fn -> :sys.replace_state(Loopyard.Remote, &%{&1 | config: nil, status: nil}) end)

      :sys.replace_state(Loopyard.Remote, fn state ->
        %{state | config: [relay: {"127.0.0.1", 1}, name: "", relay_key: nil], status: status}
      end)

      Loopyard.broadcast("remote", :remote)
    end

    test "refused, slowed down, or not reached: a sentence" do
      assert {:error, "That is not a receipt we know."} = Shop.subscribed([receipt("x")])
      assert {:error, text} = Shop.subscribed([receipt("s")])
      assert text =~ "Too many tries."
      assert text =~ "tried again when this page is opened"

      Application.put_env(:loopyard, :gateway, %{relay: "127.0.0.1:1", shop: "http://127.0.0.1:1"})

      assert {:error, text} = Shop.subscribed([receipt("h")])
      assert text =~ "could not be reached"
      # Not heard: nothing kept.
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
