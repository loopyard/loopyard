defmodule LoopyardWeb.WeekAheadTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias LoopyardWeb.UI.Home

  defp row(id, name, state, used, resets_in) do
    now = System.system_time(:second)

    %{
      account: %{id: id, name: name},
      state: state,
      windows: [%{name: "seven_day", used: used, resets_at: now + resets_in, status: nil}]
    }
  end

  test "the week ahead: an account to a lane, the one that is out first, and when it is back" do
    html =
      render_component(&Home.week_ahead/1,
        fleet: %{
          accounts: [
            row("a", "Rocketship", :ok, 0.03, 6 * 86_400),
            row("b", "Personal", :out, 1.0, 9 * 3_600 - 300),
            row("c", "GBrain", :low, 0.92, 30 * 3_600 - 300)
          ]
        }
      )

    assert html =~ "The week ahead"
    assert html =~ "Personal is back in 9 h."
    # Soonest first.
    assert [_, "Personal", "GBrain", "Rocketship"] =
             Regex.split(~r/<a[^>]*>\s*/, html)
             |> Enum.map(&(String.split(&1, "<") |> hd() |> String.trim()))
             |> Enum.take(4)

    assert html =~ ~s(aria-label="Rocketship: a new week in 6 d")
    # Seven days ahead, marked across the top.
    assert length(Regex.scan(~r/>\s*(Mon|Tue|Wed|Thu|Fri|Sat|Sun)\s*</, html)) >= 5
  end

  test "an account that is signed out gets nothing back from a new week" do
    html =
      render_component(&Home.week_ahead/1,
        fleet: %{
          accounts: [
            row("a", "Work", :refused, 0.6, 2 * 86_400),
            row("b", "Home", :ok, 0.1, 4 * 86_400)
          ]
        }
      )

    assert html =~ "Signed out"
    assert html =~ "Work needs signing in again."
  end

  test "an account whose limits are not read yet is a lane with nothing on it" do
    html =
      render_component(&Home.week_ahead/1,
        fleet: %{accounts: [%{account: %{id: "a", name: "New"}, state: :unknown, windows: []}]}
      )

    assert html =~ "New: not read yet"
  end

  test "with every account roomy, it says so" do
    html =
      render_component(&Home.week_ahead/1,
        fleet: %{accounts: [row("a", "Work", :ok, 0.2, 3 * 86_400)]}
      )

    assert html =~ "Every account has room."
  end
end
