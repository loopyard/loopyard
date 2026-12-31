defmodule Loopyard.Alerts.LedgerTest do
  use ExUnit.Case, async: true

  alias Loopyard.Alerts.{Alert, Ledger, Rules}

  defp alert(key, more \\ %{}) do
    struct!(
      Alert,
      Map.merge(
        %{kind: "needs_answer", key: key, title: "A", text: "?", path: "/", agents: ["a"]},
        more
      )
    )
  end

  defp step(ledger, alerts, now, says \\ {:tell, ["ana"]}, known \\ true) do
    rule = fn
      %{kind: "disk_full"} -> Rules.DiskFull
      _ -> Rules.NeedsAnswer
    end

    says = if is_function(says), do: says, else: fn _, _, _ -> says end
    Ledger.step(ledger, Enum.map(alerts, &{rule.(&1), &1}), now, says, fn _ -> known end)
  end

  test "told once, and withdrawn as it is over" do
    {ledger, [{:send, id, %{key: "k"}, ["ana"]}]} = step(Ledger.new(), [alert("k")], 1)
    {ledger, []} = step(ledger, [alert("k")], 2)
    {ledger, [{:withdraw, ^id, ["ana"]}]} = step(ledger, [], 3)
    assert ledger.open == %{}
  end

  test "over before anyone was told: nothing is said at all" do
    {ledger, []} = step(Ledger.new(), [alert("k")], 1, :later)
    {ledger, []} = step(ledger, [], 2)
    assert ledger.open == %{}
  end

  test "it is asked about with when it began, not when it was last seen" do
    me = self()

    says = fn _alert, _rule, since ->
      send(me, {:since, since})
      :later
    end

    {ledger, []} = step(Ledger.new(), [alert("k")], 1, says)
    {_ledger, []} = step(ledger, [alert("k")], 50, says)
    assert_received {:since, 1}
    assert_received {:since, 1}
  end

  test "what is not known is not over: a server that just started takes nothing back" do
    {ledger, [{:send, id, _, _}]} = step(Ledger.new(), [alert("k")], 1)
    ledger = ledger |> Ledger.dump() |> Jason.encode!() |> Jason.decode!() |> Ledger.load()

    {ledger, []} = step(ledger, [], 2, :later, false)
    # Its agent is back and still waits: not told again.
    {ledger, []} = step(ledger, [alert("k")], 3)
    {_ledger, [{:withdraw, ^id, ["ana"]}]} = step(ledger, [], 4)
  end

  test "not taken: told again under the same id" do
    {ledger, [{:send, id, _, _}]} = step(Ledger.new(), [alert("k")], 1)
    {_, [{:send, ^id, _, _}]} = ledger |> Ledger.untold(id) |> step([alert("k")], 2)
  end

  test "a cause that comes and goes rests between tellings" do
    disk = alert("disk_full:mac", %{kind: "disk_full", cause: "mac"})
    {ledger, [{:send, _, _, _}]} = step(Ledger.new(), [disk], 1)
    {ledger, [{:withdraw, _, _}]} = step(ledger, [], 2)
    {ledger, []} = step(ledger, [disk], 3)
    {_ledger, [{:send, _, _, _}]} = step(ledger, [disk], 13 * 3_600_000)
  end
end
