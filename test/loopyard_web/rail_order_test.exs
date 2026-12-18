defmodule LoopyardWeb.RailOrderTest do
  # By status the agents are one list with no headings, in a strip board's
  # order: whoever needs a person, then working, ready, at rest; within each,
  # the one that did something last first; never heard from, last, by name.
  use ExUnit.Case, async: true

  alias LoopyardWeb.RailLive

  test "a decision waiting goes above everything, trouble included" do
    agents = for n <- ~w(offline asker busy), do: %{id: n, name: n}

    statuses = %{
      "offline" => %{phase: :ready, waiting: false, online: false, at: 9_000},
      "asker" => %{phase: :working, waiting: true, online: true, at: 1_000},
      "busy" => %{phase: :working, waiting: false, online: true, at: 8_000}
    }

    assert [{"", listed}] = RailLive.listed("attention", agents, statuses)
    assert Enum.map(listed, & &1.name) == ~w(asker offline busy)
  end

  test "sidebar status tiles are tinted green for ready and grey for pauses" do
    import Phoenix.LiveViewTest

    row = fn status ->
      render_component(&LoopyardWeb.UI.Rail.agent_row/1,
        agent: %{id: "a", name: "Atlas"},
        status: status
      )
    end

    ready = row.(%{phase: :ready})
    assert ready =~ "text-brand-moss dark:text-brand-moss-bright"
    assert ready =~ ~s(fill-opacity="0.15")

    for status <- [%{phase: :idle}, %{phase: :ready, account_block: "Weekly limit"}] do
      paused = row.(status)
      assert paused =~ ~s(fill-opacity="0.15")
      assert paused =~ LoopyardWeb.UI.Look.quiet_class()
      refute paused =~ "text-brand-moss"
    end
  end

  test "waiting for a limit ranks below working and ready even on a recently active account" do
    statuses = %{
      "blocked" => %{phase: :ready, account_block: "Weekly limit", at: 900},
      "paused" => %{limited: %{text: "Hit your 5-hour limit"}, at: 800},
      "retry" => %{resumes_in: 30, at: 700},
      "busy" => %{phase: :working, at: 10},
      "ready" => %{phase: :ready, at: 20},
      "asker" => %{waiting: true, account_block: "Weekly limit"}
    }

    agents = for id <- Map.keys(statuses), do: %{id: id, name: id}
    assert [{"", listed}] = RailLive.listed("attention", agents, statuses)
    assert Enum.map(listed, & &1.id) == ~w(asker busy ready blocked paused retry)
  end

  test "working above done, however recently it finished; each by time; at rest below" do
    agents =
      for n <- ~w(churning finished older asleep_new asleep_old never), do: %{id: n, name: n}

    statuses = %{
      "churning" => %{phase: :working, waiting: false, at: 5_000},
      "finished" => %{phase: :ready, waiting: false, at: 6_000},
      "older" => %{phase: :working, waiting: false, at: 1_000},
      "asleep_new" => %{phase: :idle, waiting: false, at: 9_000},
      "asleep_old" => %{phase: :idle, waiting: false, at: 2_000},
      "never" => %{phase: :idle, waiting: false, at: nil}
    }

    assert [{"", listed}] = RailLive.listed("attention", agents, statuses)
    assert Enum.map(listed, & &1.name) == ~w(churning older finished asleep_new asleep_old never)
  end

  test "one list, the pressing first, then the most recent activity" do
    agents = for n <- ~w(alpha beta gamma delta asker idle), do: %{id: n, name: n}

    statuses = %{
      "alpha" => %{phase: :working, waiting: false, at: 1_000},
      "beta" => %{phase: :working, waiting: false, at: 3_000},
      "gamma" => %{phase: :working, waiting: false, at: 2_000},
      "delta" => %{phase: :working, waiting: false, at: nil},
      "asker" => %{phase: :ready, waiting: true, at: 500},
      "idle" => %{phase: :idle, waiting: false, at: 9_000}
    }

    assert [{"", listed}] = RailLive.listed("attention", agents, statuses)
    assert Enum.map(listed, & &1.name) == ~w(asker beta gamma alpha delta idle)
  end

  test "by status there are no headings over the rows; by group there are" do
    import Phoenix.LiveViewTest

    agents = [%{id: "a", name: "alpha", group: "Ops"}]
    statuses = %{"a" => %{phase: :working, waiting: false, at: 1}}

    html =
      render_component(&LoopyardWeb.UI.Rail.agent_list/1,
        sections: RailLive.listed("attention", agents, statuses),
        statuses: statuses
      )

    refute html =~ "<h2"
    refute html =~ "Working</h2>"

    html =
      render_component(&LoopyardWeb.UI.Rail.agent_list/1,
        sections: RailLive.listed("groups", agents, statuses),
        statuses: statuses,
        add: true
      )

    assert html =~ ~r/<h2[^>]*>Ops<\/h2>/
    # Under its group's heading a row does not say its group again, nor "false".
    refute html =~ "data-row-group"
    refute html =~ "false"
  end

  test "sorting and grouping are two choices: grouped, the rows keep the order chosen" do
    agents = [
      %{id: "a", name: "zeta", group: "Ops", machine_id: "m1", account_id: "x"},
      %{id: "b", name: "alpha", group: "Ops", machine_id: "m2", account_id: "x"},
      %{id: "c", name: "mid", group: nil, machine_id: "m1", account_id: nil}
    ]

    statuses = %{
      "a" => %{phase: :working, waiting: false, at: 3},
      "b" => %{phase: :idle, waiting: false, at: 2},
      "c" => %{phase: :ready, waiting: true, at: 1}
    }

    ids = fn sections ->
      for {heading, rows} <- sections, do: {heading, Enum.map(rows, & &1.id)}
    end

    # One list, no heading, by status or by name.
    assert [{"", ~w(c a b)}] = ids.(RailLive.listed({"status", "none"}, agents, statuses))
    assert [{"", ~w(b c a)}] = ids.(RailLive.listed({"name", "none"}, agents, statuses))

    # Under their groups, still by status (the working one over the idle).
    assert [{"", ["c"]}, {"Ops", ~w(a b)}] =
             ids.(RailLive.listed({"status", "group"}, agents, statuses))

    assert [{"", ["c"]}, {"Ops", ~w(b a)}] =
             ids.(RailLive.listed({"name", "group"}, agents, statuses))

    # Under their machines or accounts, by name; one with neither, last.
    names = %{{:machine, "m1"} => "Studio", {:machine, "m2"} => "Mini", {:account, "x"} => "Work"}

    assert [{"Mini", ["b"]}, {"Studio", ~w(c a)}] =
             ids.(RailLive.listed({"status", "machine"}, agents, statuses, names))

    assert [{"Work", ~w(a b)}, {"No account", ["c"]}] =
             ids.(RailLive.listed({"status", "account"}, agents, statuses, names))
  end
end
