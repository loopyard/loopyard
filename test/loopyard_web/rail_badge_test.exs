defmodule LoopyardWeb.RailBadgeTest do
  # The badge atop the agents says how many work, never who needs you: the
  # rows under it say that, each in its own place.
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias LoopyardWeb.UI.Rail

  test "the badge counts the working, not those that need you" do
    statuses = %{
      "a" => %{phase: :working, waiting: false},
      "b" => %{phase: :ready, waiting: true},
      "c" => %{phase: :ready, waiting: false}
    }

    html = render_component(&Rail.rail_badge/1, statuses: statuses, accounts: [])
    refute html =~ ~r/need/i
    assert html =~ "1 of 3 working"
  end
end
