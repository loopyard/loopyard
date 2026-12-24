defmodule Keel.MothershipTest do
  # What a hostile kernel can make a mothership do: nothing it was not
  # offered, nothing unbounded.
  use Keel.Case, async: false

  alias Keel.Mothership
  alias Keel.Mothership.Book

  @hash String.duplicate("ab", 32)

  setup ctx do
    m = TestMothership.start(self())
    on_exit(fn -> TestMothership.stop(m) end)
    bundle = TestBundles.demo("good", ctx.out)
    {:ok, m: m, bundle: bundle}
  end

  defp peer(m, served \\ fn _ -> true end) do
    %{
      id: "k1",
      pid: self(),
      hello: %{},
      version: 2,
      assigns: %{
        keel: %{book: m.book, offer: fn _ -> TestMothership.offered() end, served: served}
      }
    }
  end

  defp about, do: Keel.about(carried())

  defp call(m, message, served \\ fn _ -> true end),
    do: Tether.Handler.run(Mothership, :handle_call, message, peer(m, served))

  test "hello: keep, run, or refused; anything malformed is not understood", ctx do
    TestMothership.offer(nil)
    assert {:ok, :keep} = call(ctx.m, {:hello, about(), nil, :first_boot})
    TestMothership.offer(ctx.bundle)
    assert {:ok, {:run, offer}} = call(ctx.m, {:hello, about(), nil, :first_boot})
    assert Keel.Contract.offer?(offer)
    assert {:ok, :keep} = call(ctx.m, {:hello, about(), ctx.bundle.hash, :good})

    # A kernel of another build is offered nothing it would only refuse:
    # replacing that kernel is the host's.
    other = Map.put(about(), "build", "0123456789abcdef")
    assert {:ok, :keep} = call(ctx.m, {:hello, other, nil, :good})

    assert {:ok, {:refused, "not paid"}} =
             call(ctx.m, {:hello, about(), nil, :good}, fn _ -> {:refused, "not paid"} end)

    for bad <- [
          {:hello, Map.put(about(), "x", "y"), nil, :good},
          {:hello, about(), "short", :good},
          {:hello, about(), nil, :other},
          {:hello, about(), nil, {:rolled_back, @hash, String.duplicate("x", 2_000)}}
        ],
        do:
          assert(
            call(ctx.m, bad) in [:not_understood, {:ok, :not_understood}],
            inspect(bad, limit: 3)
          )
  end

  test "parts: only of the bundle offered now, only in range, only while served", ctx do
    TestMothership.offer(ctx.bundle)
    hash = ctx.bundle.layer
    assert {:ok, {:part, 0, bin}} = call(ctx.m, {:part, hash, 0})
    assert byte_size(bin) == min(ctx.bundle.size, 262_144)
    assert {:ok, :no_such_part} = call(ctx.m, {:part, hash, 1_000})
    assert {:ok, :no_such_part} = call(ctx.m, {:part, @hash, 0})
    assert {:ok, :no_such_part} = call(ctx.m, {:part, hash, 0}, fn _ -> {:refused, "no"} end)
    assert :not_understood = call(ctx.m, {:part, hash, 5_000})
    assert :not_understood = call(ctx.m, {:part, hash, -1})
  end

  test "progress: only events the contract has; a flood of counts is not all heard", ctx do
    Book.checked_in(ctx.m.book, "k1", self(), %{}, about(), nil, :first_boot)
    assert_receive {:kernel, "k1", _}, 5_000
    p = peer(ctx.m)

    assert :not_understood !=
             Tether.Handler.run(Mothership, :handle_cast, {:progress, {:nonsense, 1}}, p)

    refute_receive {:kernel, "k1", _}, 200

    for n <- 1..500,
        do:
          Tether.Handler.run(
            Mothership,
            :handle_cast,
            {:progress, {:fetching, @hash, rem(n, 1000), 1000}},
            p
          )

    Process.sleep(300)
    heard = for {:kernel, "k1", _} <- Process.info(self(), :messages) |> elem(1), do: 1
    assert length(heard) < 20
  end
end
