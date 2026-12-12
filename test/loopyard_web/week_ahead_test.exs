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
    # An agenda, soonest first: the one at its limit is back, the rest
    # start a new week, each on its day and at its time.
    assert [_, "Personal", "GBrain", "Rocketship"] =
             Regex.split(~r/<span class="font-semibold">/, html)
             |> Enum.map(&(String.split(&1, "<") |> hd() |> String.trim()))
             |> Enum.take(4)

    assert html =~ ~r/Personal<\/span>\s*is back/
    assert html =~ ~r/Rocketship<\/span>\s*starts a new week/
    assert html =~ "At its limit until then"
    assert html =~ "92% used until then"
    assert html =~ ~r/(Today|Tomorrow)/
    assert length(Regex.scan(~r/\d{1,2}:\d{2} (AM|PM)/, html)) == 3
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
    assert html =~ "Nothing comes back until it signs in again"
    assert html =~ "Work needs signing in again."
  end

  test "an account whose limits are not read yet is said, with no time" do
    html =
      render_component(&Home.week_ahead/1,
        fleet: %{accounts: [%{account: %{id: "a", name: "New"}, state: :unknown, windows: []}]}
      )

    assert html =~ "Its limits are not read yet"
  end

  test "with every account roomy, it says so" do
    html =
      render_component(&Home.week_ahead/1,
        fleet: %{accounts: [row("a", "Work", :ok, 0.2, 3 * 86_400)]}
      )

    assert html =~ "Every account has room."
  end

  test "an account's ring draws its figure in its own units, so 100% fits at any size" do
    row =
      row("p", "Personal", :out, 1.0, 7 * 3_600)
      |> Map.merge(%{agents: [], working: 0, spent: %{day: 0.0, week: 0.0}, trend: []})
      |> put_in([:account, :login], nil)

    html = render_component(&Home.account_rows/1, fleet: %{accounts: [row], agents: []})
    assert html =~ ~r/<text[^>]*font-size="8.5"[^>]*>\s*100<tspan[^>]*>%<\/tspan>/
  end
end
