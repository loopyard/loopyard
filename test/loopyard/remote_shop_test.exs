defmodule Loopyard.RemoteShopTest do
  # What this server knows of the subscriptions that pay for a place on
  # Loopyard's relay: the App Store's ids, the token a purchase carries for
  # this server, and handing every receipt to the shop, which decides.
  # The shop is a stand-in in this VM.
  use ExUnit.Case, async: false

  alias Loopyard.{Remote, ServerKey, Settings}

  @shop 4998

  test "five slots, each a monthly and a yearly product, and the slot of an id" do
    assert [
             {1, ["ai.loopyard.app.remote.monthly", "ai.loopyard.app.remote.yearly"]},
             {2, ["ai.loopyard.app.remote2.monthly", "ai.loopyard.app.remote2.yearly"]},
             {3, _},
             {4, _},
             {5, ["ai.loopyard.app.remote5.monthly", "ai.loopyard.app.remote5.yearly"]}
           ] = Remote.slots()

    assert length(Remote.products()) == 10
    assert Remote.slot("ai.loopyard.app.remote.yearly") == 1
    assert Remote.slot("ai.loopyard.app.remote3.monthly") == 3
    assert Remote.slot("ai.loopyard.app.remote6.monthly") == nil
    assert Remote.slot("something.else") == nil
  end

  test "the token a purchase carries for a server is a version 4 UUID made from its pin" do
    # The shop makes the same one from the same pin: this vector is checked
    # against it.
    assert Remote.account("sha256//yDfTGW7TXFszhqLmj0ByZKqgGTDCoqqVbaM6p/igVp0=") ==
             "cb1b0b11-1919-4bef-a96e-3f77fda4cdc0"

    assert Remote.account() == Remote.account(ServerKey.pin())

    assert Remote.account() =~
             ~r/\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/

    refute Remote.account("sha256//other") == Remote.account()
  end

  describe "the shop" do
    setup do
      test = self()

      # Answers by the first receipt's first letter: h here, e elsewhere,
      # r refused, s slow down, x a sentence it will not take.
      shop = fn conn, _opts ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        asked = Jason.decode!(body)
        send(test, {:shop, conn.request_path, asked})

        {status, answer} =
          case asked["receipts"] do
            ["h" <> _ | _] ->
              {200,
               %{
                 place: %{product: "ai.loopyard.app.remote.monthly", until: 1_800_000_000_000},
                 subscriptions: [
                   %{
                     product: "ai.loopyard.app.remote.monthly",
                     state: "here",
                     until: 1_800_000_000_000,
                     reason: nil
                   },
                   %{product: "not.ours", state: "here", until: nil, reason: nil}
                 ]
               }}

            ["e" <> _ | _] ->
              {200,
               %{
                 place: nil,
                 subscriptions: [
                   %{
                     product: "ai.loopyard.app.remote.yearly",
                     state: "elsewhere",
                     until: 1_800_000_000_000,
                     reason: nil
                   },
                   %{
                     product: "ai.loopyard.app.remote2.monthly",
                     state: "refused",
                     until: nil,
                     reason: "That subscription was refunded."
                   }
                 ]
               }}

            ["s" <> _ | _] ->
              {429, %{error: "Too many tries."}}

            ["x" <> _ | _] ->
              {422, %{error: "That is not a receipt we know."}}

            _ ->
              {200, %{place: nil, subscriptions: []}}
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

    test "every receipt goes with this server's pin, and the shop's answer is what is said" do
      assert {:ok, said} = Remote.subscribed([receipt("h"), receipt("b")])

      assert_receive {:shop, "/commerce/apple/receipts", asked}
      assert asked == %{"pin" => ServerKey.pin(), "receipts" => [receipt("h"), receipt("b")]}

      assert said.place == %{product: "ai.loopyard.app.remote.monthly", until: 1_800_000_000_000}

      # Only what is sold here is shown.
      assert [%{product: "ai.loopyard.app.remote.monthly", state: :here, reason: nil}] =
               said.subscriptions

      # What the page shows between visits: the place, and no receipt.
      assert Remote.place() == said.place
      refute Settings.all() |> Jason.encode!() =~ receipt("h")
    end

    test "a move names the one to use here; no place is kept when the shop gives none" do
      Settings.put("remote_place", %{"product" => "ai.loopyard.app.remote.yearly", "until" => 1})

      assert {:ok, said} =
               Remote.subscribed([receipt("e")], "ai.loopyard.app.remote.yearly")

      assert_receive {:shop, _, %{"move" => "ai.loopyard.app.remote.yearly"}}
      assert said.place == nil

      assert [
               %{product: "ai.loopyard.app.remote.yearly", state: :elsewhere},
               %{product: "ai.loopyard.app.remote2.monthly", state: :refused, reason: reason}
             ] = said.subscriptions

      assert reason == "That subscription was refunded."
      assert Remote.place() == nil

      # None at all: the shop is still asked, for this server's place.
      assert {:ok, %{place: nil, subscriptions: []}} = Remote.subscribed([])
      assert_receive {:shop, _, %{"receipts" => []} = asked}
      refute Map.has_key?(asked, "move")
    end

    test "refused, slowed down, or not reached: a sentence" do
      assert {:error, "That is not a receipt we know."} = Remote.subscribed([receipt("x")])
      assert {:error, text} = Remote.subscribed([receipt("s")])
      assert text =~ "Too many tries."
      assert text =~ "tried again when this page is opened"

      Application.put_env(:loopyard, :gateway, %{relay: "127.0.0.1:1", shop: "http://127.0.0.1:1"})

      assert {:error, text} = Remote.subscribed([receipt("h")])
      assert text =~ "could not be reached"
      assert text =~ "tried again when this page is opened"
    end

    test "what is not a receipt, or not ours to move, never leaves" do
      assert {:error, _} = Remote.subscribed(["short"])
      assert {:error, _} = Remote.subscribed([receipt("h")], "something.else")
      assert {:error, _} = Remote.subscribed(List.duplicate(receipt("h"), 11))
      refute_receive {:shop, _, _}, 200
    end
  end
end
