defmodule Keel.ContractTest do
  # Every field the contract carries is bounded, and a message no clause
  # takes is not understood and dropped, on the kernel's side as on the
  # mothership's (`Keel.MothershipTest`).
  use ExUnit.Case, async: true

  alias Keel.Contract

  @hash String.duplicate("ab", 32)

  test "a hash is 64 lowercase hex digits, nothing else" do
    assert Contract.hash?(@hash)
    refute Contract.hash?(String.upcase(@hash))
    refute Contract.hash?(String.duplicate("g", 64))
    refute Contract.hash?(@hash <> "a")
    refute Contract.hash?(:atom)
  end

  test "what a kernel says it is: exactly its keys, each a short line" do
    about = Keel.about(Keel.carried(:keel, [:keel]))
    assert Contract.about?(about)
    refute Contract.about?(Map.put(about, "extra", "x"))
    refute Contract.about?(Map.delete(about, "build"))
    refute Contract.about?(%{about | "otp" => String.duplicate("9", 200)})
    refute Contract.about?(%{about | "os" => "unix\ndarwin"})
    refute Contract.about?(%{about | "elixir" => 120})
    refute Contract.about?(%{about | "arch" => <<0xFF>>})
  end

  test "how a kernel came to run what it runs" do
    for state <- [:first_boot, :good, :trial, {:rolled_back, @hash, "it did not start"}],
        do: assert(Contract.state?(state))

    refute Contract.state?(:other)
    refute Contract.state?({:rolled_back, "short", "x"})
    refute Contract.state?({:rolled_back, @hash, String.duplicate("x", 1_025)})
    refute Contract.state?({:rolled_back, @hash, <<0xFF>>})
  end

  test "an offer: its parts agree with its size, and it fits the limits" do
    offer = %{
      "hash" => @hash,
      "size" => 300_000,
      "parts" => 2,
      "name" => "v1",
      "needs" => %{"contract" => 1, "otp" => "29", "elixir" => "1.20.2", "build" => "abc"}
    }

    assert Contract.offer?(offer)
    refute Contract.offer?(%{offer | "parts" => 3})
    refute Contract.offer?(%{offer | "size" => 0})
    refute Contract.offer?(%{offer | "size" => Contract.max_bundle_bytes() + 1, "parts" => 1025})
    refute Contract.offer?(Map.put(offer, "more", 1))
    refute Contract.offer?(%{offer | "needs" => Map.delete(offer["needs"], "build")})
    refute Contract.offer?(%{offer | "needs" => %{offer["needs"] | "contract" => "1"}})
    refute Contract.offer?(%{offer | "name" => ""})
  end

  test "progress events" do
    good = [
      {:fetching, @hash, 3, 12},
      {:verifying, @hash},
      {:loading, @hash},
      {:waiting, @hash},
      {:trial, @hash},
      {:good, @hash},
      {:rolled_back, @hash, nil, "it did not start"},
      {:rolled_back, @hash, @hash, "it did not start"},
      {:refused, @hash, :already_failed, "it did not start"}
    ]

    for event <- good, do: assert(Contract.event?(event), inspect(event))

    bad = [
      {:fetching, @hash, 13, 12},
      {:fetching, @hash, -1, 12},
      {:fetching, @hash, 1, 2_000},
      {:started, @hash},
      {:refused, @hash, :because, "x"},
      {:refused, @hash, :wrong_runtime, String.duplicate("x", 1_025)},
      {:rolled_back, @hash, "nope", "x"},
      {:good, "short"},
      :fetching
    ]

    for event <- bad, do: refute(Contract.event?(event), inspect(event))
  end

  test "the kernel's handler takes only what a mothership may say" do
    peer = %{id: nil, hello: %{}, assigns: %{node: self()}, version: 1, pid: self()}
    handler = Keel.Node.Handler
    Code.ensure_loaded!(handler)

    assert {:ok, _} = Tether.Handler.run(handler, :handle_cast, {:good, @hash}, peer)
    assert_received {:good, @hash}
    assert {:ok, _} = Tether.Handler.run(handler, :handle_cast, {:now, @hash}, peer)
    assert_received {:now, @hash}
    assert {:ok, _} = Tether.Handler.run(handler, :handle_cast, :ask_again, peer)
    assert_received :ask_again

    for message <- [{:good, "short"}, {:run, %{}}, {:retry, @hash}, :stop, {:good, @hash, 1}],
        do: assert(Tether.Handler.run(handler, :handle_cast, message, peer) == :not_understood)

    assert Tether.Handler.run(handler, :handle_call, :ping, peer) == :not_understood

    # A hash of the right length that is not hex is taken by the clause and dropped.
    assert {:ok, _} =
             Tether.Handler.run(handler, :handle_cast, {:good, String.duplicate("Z", 64)}, peer)

    refute_received {:good, _}
  end
end
