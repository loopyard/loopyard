defmodule LoopyardWeb.AccountsWeekTest do
  # The accounts page: the inference of every account as one chart, the
  # last seven days stacked and the seven ahead marked where each week
  # resets; then every account as a row with its bar.
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias LoopyardWeb.UI.{Display, Home, Words}

  @hour 3_600_000

  defp row(id, name, used, resets_in, usd \\ nil) do
    now = System.system_time(:second)

    account = %Loopyard.Account{
      id: id,
      name: name,
      limits: %{
        "unifiedWindows" => %{
          "seven_day" => %{"utilization" => used, "resetsAt" => now + resets_in}
        }
      }
    }

    trend =
      for i <- 0..27, do: %{at: i * 6 * @hour, usd: if(usd && i == 20, do: usd, else: 0.0)}

    %{
      account: account,
      state: :ok,
      windows: Loopyard.Accounts.windows(account),
      agents: 1,
      working: 0,
      spent: %{day: 0.0, week: usd || 0.0},
      trend: trend
    }
  end

  defp fleet(rows), do: %{accounts: rows, spent: %{week: 6.0}}

  test "the figure over the chart is the same as the badge atop the column" do
    rows = [row("a", "Work", 0.4, 2 * 86_400, 4.5), row("b", "Home", 0.25, 5 * 86_400, 1.5)]
    html = render_component(&Home.inference_week/1, fleet: fleet(rows))

    share = Display.week_used_share(Enum.map(rows, & &1.account))
    assert html =~ ~s(id="accounts-week-title")
    assert html =~ "#{Words.percent_text(share)}% used"
    assert html =~ "33% used"
  end

  test "the past is stacked by account in its own shade; the days ahead only mark each reset" do
    rows = [
      row("a", "Work", 0.4, 30 * 3_600, 4.5),
      row("b", "Home", 0.25, 5 * 86_400, 1.5),
      # A reset further away than the chart reaches is not drawn.
      row("c", "Later", 0.1, 9 * 86_400)
    ]

    html = render_component(&Home.inference_week/1, fleet: fleet(rows))

    # Each account's spend in the shade the ring and Home give it.
    assert html =~ ~r/title="Work"[^>]*class="block flex-none bg-brand-iris dark/
    assert html =~ ~r/title="Home"[^>]*class="block flex-none bg-brand-iris\/70/

    # A mark at each reset, in the account's shade, saying whose and when;
    # nothing else is drawn ahead.
    marks = Regex.scan(~r/<span[^>]*data-reset-mark[^>]*>/, html)
    assert length(marks) == 2

    assert html =~
             ~r/aria-label="Work resets (Today|Tomorrow|[A-Z][a-z]+day) \d{1,2}:\d{2} (AM|PM)"/

    assert html =~ ~r/aria-label="Home resets/
    refute html =~ "Later resets"

    assert html =~ "7 days ago"
    assert html =~ "Now"
    assert html =~ "7 days ahead"
    refute html =~ "The week ahead"
    # Under the chart, each pin said in words.
    assert html =~ ~r/id="accounts-resets"/
    assert html =~ "starts a new week"
  end

  test "every account is a row: its ring, its figures and its own fourteen days, opening its page" do
    rows = [row("a", "Work", 0.4, 2 * 86_400, 4.5), row("b", "Home", 0.95, 9 * 86_400)]
    html = render_component(&Home.account_rows/1, fleet: %{accounts: rows, agents: []})

    assert html =~ ~s(href="/accounts/a")
    assert html =~ ~s(href="/accounts/b")
    # Every account the same two rings: the week and the 5 hours.
    assert length(Regex.scan(~r/role="meter"/, html)) == 4
    # Each on the chart's own axis; a pin only where the week resets within it.
    assert length(Regex.scan(~r/data-week-chart/, html)) == 2
    assert length(Regex.scan(~r/data-reset-mark/, html)) == 1
    assert html =~ ~r/Week \d+%, resets in \d+ (day|hour)/
    # The agents are on the account's own page, not listed here.
    refute html =~ ~s(href="/agents/)
  end
end
