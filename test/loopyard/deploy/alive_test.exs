defmodule Loopyard.Deploy.AliveTest do
  use Loopyard.Case, async: false

  # 2026-12-26: a deploy that changed a struct went through every process in
  # turn, two seconds for each that never answers, and was given up on.
  test "what holds a struct is found in time, whoever does not answer", ctx do
    # Its server runs once something is said to it.
    :ok = Agents.send_message(agent(ctx).id, "hello")
    test = self()

    deaf =
      for _ <- 1..30 do
        :proc_lib.spawn_link(fn ->
          send(test, :up)
          Process.sleep(:infinity)
        end)
      end

    for _ <- deaf, do: assert_receive(:up)

    {us, held} =
      :timer.tc(fn -> Loopyard.Deploy.Alive.holding(["Elixir.Loopyard.Agent"]) end)

    assert "Loopyard.Agents.Server" in held["Elixir.Loopyard.Agent"]
    assert us < 20_000_000
  end
end
