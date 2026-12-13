defmodule LoopyardWeb.RailOrderTest do
  # By status, each section puts the agent that did something last first;
  # an agent never heard from goes last, by name.
  use ExUnit.Case, async: true

  alias LoopyardWeb.RailLive

  test "within a status, the most recent activity is first" do
    agents = for n <- ~w(alpha beta gamma delta), do: %{id: n, name: n}

    statuses = %{
      "alpha" => %{phase: :working, waiting: false, at: 1_000},
      "beta" => %{phase: :working, waiting: false, at: 3_000},
      "gamma" => %{phase: :working, waiting: false, at: 2_000},
      "delta" => %{phase: :working, waiting: false, at: nil}
    }

    assert [{"Working", listed}] = RailLive.listed("attention", agents, statuses)
    assert Enum.map(listed, & &1.name) == ~w(beta gamma alpha delta)
  end
end
