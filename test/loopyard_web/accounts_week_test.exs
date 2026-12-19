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

  test "an exhausted short window never fills the week or hides a missing reading" do
    alias LoopyardWeb.UI.{Graph, Look}
    short = %{"utilization" => 1.0, "resetsAt" => System.system_time(:second) + 3600}

    account = %Loopyard.Account{
      limits: %{"status" => "rejected", "unifiedWindows" => %{"five_hour" => short}}
    }

    assert is_nil(Display.week_used_share([account]))
    week = %{"utilization" => 0.76, "resetsAt" => System.system_time(:second) + 86_400}
    blocked = put_in(account.limits["unifiedWindows"]["seven_day"], week)
    other = row("a", "Studio", 0.48, 86_400).account
    assert Display.week_used([blocked, other, account]) == "62% used"

    assert {"5-hour limit", :quiet} = Look.status_words(%{phase: :ready}, account)
    assert {"5-hour limit", :quiet} = Look.status_words(%{phase: :idle}, account)
    assert {"Needs you", :ask} = Look.status_words(%{waiting: true}, account)
    assert {"Working", :live} = Look.status_words(%{phase: :working}, account)

    html =
      render_component(&Display.account_use/1,
        name: "Work",
        used: nil,
        word: "5-hour limit",
        limits: Graph.limits(Loopyard.Accounts.windows(account))
      )

    assert html =~ "100%"
    assert html =~ "—"
    assert length(Regex.scan(~r/role="meter"/, html)) == 1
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
    assert html =~ ~r/title="Home"[^>]*class="block flex-none bg-sky-600/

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
    refute html =~ "accounts-resets"
  end

  test "the rows key all five series across providers and simultaneous resets" do
    now = System.system_time(:second)

    rows =
      for i <- 0..4 do
        r = row("a#{i}", "Plan #{i}", 0.4, 3600, 1.0)
        r = put_in(r.account.kind, if(i == 1, do: "codex"))
        %{r | windows: Enum.map(r.windows, &%{&1 | resets_at: now + 3600})}
      end

    chart = render_component(&Home.inference_week/1, fleet: fleet(rows), now: now)
    list = render_component(&Home.account_rows/1, fleet: fleet(rows), now: now)
    assert length(Regex.scan(~r/data-reset-mark/, chart)) == 5

    assert Enum.count(LazyHTML.query(LazyHTML.from_fragment(chart), "[data-week-ahead] > span")) ==
             1

    assert length(Regex.scan(~r/data-account-key/, list)) == 5

    for {maker, icon} <- [{"Anthropic", "claude"}, {"OpenAI", "openai"}] do
      selector = ~s|[data-provider="#{maker}"] h2 img[src="/icons/providers/#{icon}.svg"]|
      assert Enum.count(LazyHTML.query(LazyHTML.from_fragment(list), selector)) == 1
    end

    assert list =~ ~r/Week 40%, resets (Today|Tomorrow) \d{1,2}:\d{2}\x{A0}(AM|PM)/u

    colors =
      for i <- 0..4 do
        color = LoopyardWeb.UI.Graph.shade({:account, i})
        assert chart =~ ~s|title="Plan #{i}" class="block flex-none #{color}"|

        row =
          LazyHTML.from_fragment(list)
          |> LazyHTML.query("#account-a#{i} [data-account-key]")
          |> LazyHTML.attribute("class")

        assert String.ends_with?(hd(row), color)
        color
      end

    assert length(Enum.uniq(colors)) == 5
  end

  test "usage keeps partial and unavailable estimates in the cost column" do
    r = row("a", "Studio", 0.5, 3600)

    spent = %{
      tokens_day: 120,
      unpriced_day: 120,
      tokens_week: 20_000,
      unpriced_week: 120,
      week: 4.5
    }

    html = render_component(&Home.account_rows/1, fleet: fleet([%{r | spent: spent}]))

    table =
      html |> LazyHTML.from_fragment() |> LazyHTML.query(~s|table[aria-label="Usage for Studio"]|)

    cells = fn selector ->
      table |> LazyHTML.query(selector) |> Enum.map(&String.trim(LazyHTML.text(&1)))
    end

    assert cells.("thead th") == ["Period", "Tokens", "API estimate"]
    assert cells.("tbody th") == ["24 h", "7 days"]
    assert cells.("tbody td:first-of-type") == ["120", "20k"]
    assert ["No estimate", partial] = cells.("tbody td:last-child")
    assert partial =~ ~r/Partial\s*≈\$4.50/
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
