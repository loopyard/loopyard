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
    assert html =~ "1 working · 1 ready"
    refute html =~ " of 3"

    ready = render_component(&Rail.rail_badge/1, statuses: %{"c" => statuses["c"]}, accounts: [])
    assert ready =~ "1 ready"
    refute ready =~ "working"

    idle = %{"d" => %{phase: :idle, waiting: false}}
    assert render_component(&Rail.rail_badge/1, statuses: idle, accounts: []) =~ "All quiet"
  end

  test "the badge is plain at rest, shaded only while Home is open" do
    rest = render_component(&Rail.rail_badge/1, statuses: %{}, accounts: [])
    [classes] = Regex.run(~r/id="rail-home"[^>]*class="([^"]*)"/, rest, capture: :all_but_first)
    refute classes =~ ~r/(^|\s)(dark:)?bg-/

    open = render_component(&Rail.rail_badge/1, statuses: %{}, accounts: [], on: true)
    [classes] = Regex.run(~r/id="rail-home"[^>]*class="([^"]*)"/, open, capture: :all_but_first)
    assert classes =~ "bg-black/10"
  end
end
