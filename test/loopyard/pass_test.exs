defmodule Loopyard.PassTest do
  # The pass as a small state machine, alone: which machine it takes next,
  # the proof it waits for, where it stops, what it passes over, and what
  # it is after being read back from disk.
  use ExUnit.Case, async: true

  alias Loopyard.Pass

  defp behind(ids, current \\ []) do
    fn id ->
      cond do
        id in ids -> :behind
        id in current -> :current
        true -> :away
      end
    end
  end

  defp pass(opts \\ []), do: Pass.new(~w(a b c), Keyword.merge([now: 0], opts))

  # A machine through its three steps.
  defp through(pass, id),
    do: pass |> Pass.switching(id) |> Pass.proved(id) |> Pass.picked_up(id)

  test "one machine at a time, in order, each through its steps before the next" do
    all = behind(~w(a b c))
    {p, {:drain, "a"}} = Pass.next(pass(), all)
    assert {p.at, p.step} == {"a", :draining}
    # Not through yet: nothing else is taken.
    assert {^p, nil} = Pass.next(p, all)

    p = Pass.switching(p, "a")
    assert p.step == :switching
    assert {^p, nil} = Pass.next(p, all)

    p = Pass.proved(p, "a")
    assert p.step == :picking_up
    assert {^p, nil} = Pass.next(p, all)

    {p, {:drain, "b"}} = p |> Pass.picked_up("a") |> Pass.next(all)
    {p, {:drain, "c"}} = p |> through("b") |> Pass.next(all)
    {p, :done} = p |> through("c") |> Pass.next(all)
    assert p.state == :done
    assert p.moved == ~w(a b c)
  end

  test "a step said of another machine, or out of turn, changes nothing" do
    {p, {:drain, "a"}} = Pass.next(pass(), behind(~w(a b c)))
    assert Pass.picked_up(p, "a") == p
    assert Pass.picked_up(p, "b") == p
    assert Pass.pass_over(p, "b", "busy") == p
  end

  test "a machine already up to date counts as moved without being drained" do
    {p, {:drain, "b"}} = Pass.next(pass(), behind(~w(b c), ~w(a)))
    assert p.moved == ~w(a)
    {p, {:drain, "c"}} = p |> through("b") |> Pass.next(behind(~w(c), ~w(a b)))
    assert p.moved == ~w(a b)
  end

  test "a failure stops the pass: its agents are picked up first, moved machines stay, the rest are never drained" do
    all = behind(~w(a b c))
    {p, _} = Pass.next(pass(), all)
    {p, {:drain, "b"}} = p |> through("a") |> Pass.next(all)
    p = p |> Pass.switching("b") |> Pass.failing("b", "It went back to the software before.")

    # Still that machine's turn until its agents carry on.
    assert {p.at, p.step, p.state} == {"b", :picking_up, :going}
    assert {^p, nil} = Pass.next(p, all)

    p = Pass.picked_up(p, "b")
    assert p.state == :stopped
    assert p.stopped == %{machine: "b", why: "It went back to the software before."}
    assert p.moved == ~w(a)
    assert p.back == %{"b" => "It went back to the software before."}
    assert p.at == nil
    # Nothing more is taken, whatever links.
    assert {^p, nil} = Pass.next(p, all)
    assert Pass.attached(p, "c") == p
    refute Pass.going?(p)
  end

  test "a failure while draining stops it the same way" do
    {p, {:drain, "a"}} = Pass.next(pass(), behind(~w(a b c)))
    p = p |> Pass.failing("a", "Its link dropped.") |> Pass.picked_up("a")
    assert p.state == :stopped and p.moved == []
  end

  test "a machine not linked is passed over, and catches up when it links" do
    {p, {:drain, "a"}} = Pass.next(pass(), behind(~w(a c)))
    {p, {:drain, "c"}} = p |> through("a") |> Pass.next(behind(~w(a c)))
    assert p.passed == %{"b" => "away"}

    # It links while the pass is still going: it takes its turn next.
    p = Pass.attached(p, "b")
    assert p.passed == %{}
    {p, {:drain, "b"}} = p |> through("c") |> Pass.next(behind(~w(b), ~w(a c)))
    {p, :done} = p |> through("b") |> Pass.next(behind([], ~w(a b c)))
    assert p.moved == ~w(a c b)
  end

  test "a machine that links after the pass is done still catches up" do
    {p, {:drain, "a"}} = Pass.next(Pass.new(~w(a b), now: 0), behind(~w(a)))
    {p, :done} = p |> through("a") |> Pass.next(behind(~w(a)))
    assert p.state == :done and p.passed == %{"b" => "away"}

    p = Pass.attached(p, "b")
    assert p.state == :going
    {p, {:drain, "b"}} = Pass.next(p, behind(~w(b), ~w(a)))
    {p, :done} = p |> through("b") |> Pass.next(behind([], ~w(a b)))
    assert p.moved == ~w(a b)
    # A machine that was never passed over changes nothing by linking.
    assert Pass.attached(p, "a") == p
  end

  test "a machine that cannot be moved now is passed over untouched, and not asked again in this pass" do
    all = behind(~w(a b c))
    {p, {:drain, "a"}} = Pass.next(pass(by: :itself), all)
    p = Pass.pass_over(p, "a", "busy")
    assert p.at == nil and p.moved == []

    {p, {:drain, "b"}} = Pass.next(p, all)
    p = Pass.pass_over(p, "b", "waiting")
    {p, {:drain, "c"}} = Pass.next(p, all)
    {p, :done} = p |> through("c") |> Pass.next(all)
    assert p.moved == ~w(c)
    assert p.passed == %{"a" => "busy", "b" => "waiting"}
    # Linking does not bring those back: only one that was away.
    assert Pass.attached(p, "a") == p
  end

  test "machines that are no more are left out" do
    {p, {:drain, "a"}} = Pass.next(pass(), behind(~w(a b c)))
    p = Pass.only(p, ~w(b c))
    assert p.order == ~w(b c) and p.at == nil
    {_, {:drain, "b"}} = Pass.next(p, behind(~w(b c)))
  end

  test "read back from disk mid-pass, it goes on from the same machine and step" do
    all = behind(~w(a b c))
    {p, _} = Pass.next(pass(by: :itself), all)
    {p, {:drain, "b"}} = p |> through("a") |> Pass.next(all)

    for step <- [
          p,
          Pass.switching(p, "b"),
          p |> Pass.switching("b") |> Pass.proved("b"),
          p |> Pass.switching("b") |> Pass.failing("b", "why")
        ] do
      kept = step |> Pass.dump() |> Jason.encode!() |> Jason.decode!() |> Pass.load()
      assert kept == step
    end

    stopped = p |> Pass.failing("b", "why") |> Pass.picked_up("b")
    assert stopped |> Pass.dump() |> Jason.encode!() |> Jason.decode!() |> Pass.load() == stopped

    # This server's own machine restarting its server is part of the pass:
    # read back while switching, it waits for the same proof.
    back = p |> Pass.switching("b") |> Pass.dump() |> Pass.load()
    assert {^back, nil} = Pass.next(back, all)
    {_, {:drain, "c"}} = back |> Pass.proved("b") |> Pass.picked_up("b") |> Pass.next(all)

    assert Pass.load(%{"nothing" => true}) == nil
    assert Pass.load(nil) == nil
  end
end
