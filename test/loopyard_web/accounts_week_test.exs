defmodule LoopyardWeb.AccountsWeekTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias LoopyardWeb.UI.{Display, Home, Words}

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

    tokens = if usd, do: 1_000_000, else: 0
    turns = [%{at: now * 1000 - 2 * 86_400_000, usd: usd || 0, tokens: tokens}]

    %{
      account: account,
      state: :ok,
      windows: Loopyard.Accounts.windows(account),
      agents: 1,
      working: 0,
      spent: %{day: 0.0, week: usd || 0.0, tokens_week: tokens, tokens_day: 0},
      trend: Loopyard.Fleet.trend(turns, now * 1000)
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

  defp fleet(rows) do
    %{
      accounts: rows,
      spent: %{
        week: Enum.sum(for row <- rows, do: row.spent.week),
        tokens_week: Enum.sum(for row <- rows, do: row.spent.tokens_week),
        unpriced_week: Enum.sum(for row <- rows, do: row.spent[:unpriced_week] || 0)
      },
      previous_week: nil,
      other_usage: nil
    }
  end

  test "the overview compares separate token and spend totals, without quota or reset figures" do
    a = row("a", "Work", 0.4, 86_400, 4.5)
    b = row("b", "Home", 0.25, 2 * 86_400, 1.5)
    prior = %{tokens: 1_000_000, usd: 8, unpriced: 0}

    html =
      render_component(&Home.inference_week/1, fleet: %{fleet([a, b]) | previous_week: prior})

    doc = LazyHTML.from_fragment(html)
    tokens = LazyHTML.query(doc, ~s|[data-week-metric="Tokens"]|)
    cost = LazyHTML.query(doc, ~s|[data-week-metric="Est. API cost"]|)

    assert LazyHTML.text(tokens) =~ "2.0M"
    assert LazyHTML.text(tokens) =~ "+100% vs prior 7d"
    assert LazyHTML.text(cost) =~ "≈$6.00"
    assert LazyHTML.text(cost) =~ "−25% vs prior 7d"
    refute html =~ "% used"
    refute html =~ "reset"
    refute html =~ "ahead"
    refute html =~ "short-context"

    for metric <- [tokens, cost] do
      assert Enum.count(LazyHTML.query(metric, ~s|[role="img"] > span|)) == 7
    end

    # Both accounts used the same token count but Work cost three times as much.
    assert LazyHTML.attribute(LazyHTML.query(tokens, ~s|[title="Work"]|), "style") == [
             "height: 50.0%"
           ]

    assert LazyHTML.attribute(LazyHTML.query(cost, ~s|[title="Work"]|), "style") == [
             "height: 75.0%"
           ]
  end

  test "a short record or zero baseline shows daily averages without inventing a comparison" do
    r = row("a", "Studio", 0.5, 3600, 14.0)
    r = put_in(r.spent.tokens_week, 4_131_600_000)

    for prior <- [nil, %{tokens: 0, usd: 0, unpriced: 0}] do
      html = render_component(&Home.inference_week/1, fleet: %{fleet([r]) | previous_week: prior})
      assert html =~ "4.13B"
      assert html =~ "590.2M per day"
      assert html =~ "$2.00 per day"
      refute html =~ "vs prior"
    end

    assert Words.count(999_949_999) == "999.9M"
    assert Words.count(999_950_000) == "1.0B"
  end

  test "unknown and partial prices do not imply free usage or a drop in spend" do
    r = row("a", "Studio", 0.5, 3600, 7.0)
    prior = %{tokens: 500_000, usd: 8, unpriced: 0}
    data = %{fleet([r]) | previous_week: prior}
    partial = put_in(data.spent.unpriced_week, 100)
    html = render_component(&Home.inference_week/1, fleet: partial)
    assert html =~ "Partial estimate"
    assert html =~ "≈$7.00"
    assert html =~ "+100% vs prior 7d"
    refute html =~ "−13%"

    prior_partial = put_in(data.previous_week.unpriced, 10)
    html = render_component(&Home.inference_week/1, fleet: prior_partial)
    assert html =~ "$1.00 per day"
    refute html =~ "−13%"

    unknown = %{data | spent: %{tokens_week: 1_000_000, week: 0, unpriced_week: 1_000_000}}
    html = render_component(&Home.inference_week/1, fleet: unknown)
    assert html =~ "No estimate"
    assert html =~ "1.0M"
    refute html =~ "$0"
    assert Enum.count(LazyHTML.query(LazyHTML.from_fragment(html), ~s|[role="img"]|)) == 1
  end

  test "five accounts retain their series colours when grouped, with resets only in account details" do
    now = System.system_time(:second)

    rows =
      for i <- 0..4 do
        r = row("a#{i}", "Plan #{i}", 0.4, 3600, 1.0)
        r = put_in(r.account.kind, if(i == 1, do: "codex"))
        %{r | windows: Enum.map(r.windows, &%{&1 | resets_at: now + 3600})}
      end

    chart = render_component(&Home.inference_week/1, fleet: fleet(rows))
    list = render_component(&Home.account_rows/1, fleet: fleet(rows), now: now)
    refute chart =~ "data-reset-mark"
    assert length(Regex.scan(~r/Week 40%, resets/, list)) == 5
    assert length(Regex.scan(~r/data-account-key/, list)) == 5

    for {maker, icon} <- [{"Anthropic", "claude"}, {"OpenAI", "openai"}] do
      selector = ~s|[data-provider="#{maker}"] h3 img[src="/icons/providers/#{icon}.svg"]|
      assert Enum.count(LazyHTML.query(LazyHTML.from_fragment(list), selector)) == 1
    end

    assert list =~ ~r/Week 40%, resets (Today|Tomorrow) \d{1,2}:\d{2}\x{A0}(AM|PM)/u

    colors =
      for i <- 0..4 do
        color = LoopyardWeb.UI.Graph.shade({:account, i})

        assert Enum.count(LazyHTML.query(LazyHTML.from_fragment(chart), ~s|[title="Plan #{i}"]|)) ==
                 2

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

  test "rows compare weekly figures, then expand to full limits, periods and account links" do
    rows = [row("a", "Work", 0.4, 2 * 86_400, 4.5), row("b", "Home", 0.95, 9 * 86_400)]
    html = render_component(&Home.account_rows/1, fleet: fleet(rows))
    doc = LazyHTML.from_fragment(html)

    assert Enum.count(LazyHTML.query(doc, "#account-rows [data-provider] details:not([open])")) ==
             2

    summary = LazyHTML.query(doc, "#account-a summary") |> LazyHTML.text()
    assert summary =~ "Work"
    assert summary =~ "1.0M"
    assert summary =~ "≈$4.50"
    assert summary =~ "Week 40%"
    refute summary =~ "24 h"
    assert LazyHTML.text(LazyHTML.query(doc, "#account-b summary")) =~ "Week 95%"
    assert html =~ ~s(href="/accounts/a")
    assert html =~ ~s(href="/accounts/b")
    assert length(Regex.scan(~r/role="meter"/, html)) == 4
    assert html =~ ~r/Week \d+%, resets in \d+ (day|hour)/
    refute html =~ ~s(href="/agents/)
    refute html =~ "data-week-chart"
  end

  test "a 5-hour limit stays visible on a collapsed row" do
    r = row("a", "Studio", 0.5, 3600)
    short = %{name: "five_hour", used: 1.0, resets_at: System.system_time(:second) + 3600}
    r = %{r | state: :out, windows: [short | r.windows]}
    doc = render_component(&Home.account_rows/1, fleet: fleet([r])) |> LazyHTML.from_fragment()
    assert LazyHTML.text(LazyHTML.query(doc, "#account-a summary")) =~ "5-hour limit"
    assert LazyHTML.text(LazyHTML.query(doc, "#account-a")) =~ "5 hours 100%, resets"
  end
end
