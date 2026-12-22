defmodule LoopyardWeb.StayAwakePageTest do
  # Stay awake on a machine's page (`LoopyardRunner.Awake`): the row reads
  # what the machine says it can do (its "services" fact) and the server's
  # switch, which is kept here and said to the runner as it attaches and
  # when it changes. Machines are attached as the test process, so what
  # is said to the runner arrives here as `{:send, term}`.
  use Loopyard.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @endpoint LoopyardWeb.Endpoint

  setup do
    {machine, _link} = joined("awake-#{System.unique_integer([:positive])}")
    on_exit(fn -> Machines.remove(machine.id) end)
    {:ok, conn: Loopyard.TestSession.conn(build_conn(), "Pat", "owner"), mac: machine}
  end

  defp attach(ctx, services) do
    facts = if services, do: %{"services" => services}, else: %{}
    :ok = Machines.attach(ctx.mac.id, self(), facts, [], :direct)
  end

  defp page(conn, ctx) do
    {:ok, view, _html} = live(conn, "/machines/#{ctx.mac.id}")
    view
  end

  defp row(view), do: view |> element("#setting-awake-page") |> render() |> text()

  defp text(html),
    do: html |> String.replace(~r/<[^>]*>/, " ") |> String.split() |> Enum.join(" ")

  @available %{"shell" => "available", "screen" => "unsupported", "awake" => "available"}

  test "on by default, said to the runner as it attaches; off and on from the row", ctx do
    attach(ctx, @available)
    assert_receive {:send, {:set_awake, true}}

    view = page(ctx.conn, ctx)
    assert row(view) =~ "Stay awake On"
    # Under "This machine", not under Get in.
    refute view |> element("#machine-get-in") |> render() =~ "Stay awake"

    view |> element("#setting-awake-page") |> render_click()
    assert render(view) =~ "Its display can still sleep."
    assert view |> element("#awake-change") |> render() =~ "Turn off"
    view |> element("#awake-change") |> render_click()
    assert Machines.get(ctx.mac.id).awake == false
    assert_receive {:send, {:set_awake, false}}
    assert row(view) =~ "Stay awake Off"

    # A runner attaching again is told what is kept.
    attach(ctx, @available)
    assert_receive {:send, {:set_awake, false}}

    view |> element("#setting-awake-page") |> render_click()
    assert view |> element("#awake-change") |> render() =~ "Turn on"
    view |> element("#awake-change") |> render_click()
    assert Machines.get(ctx.mac.id).awake == true
    assert_receive {:send, {:set_awake, true}}
    assert row(view) =~ "Stay awake On"
  end

  test "set up with --no-awake: says so, with no switch", ctx do
    attach(ctx, Map.put(@available, "awake", "refused"))
    view = page(ctx.conn, ctx)
    assert row(view) =~ "Stay awake Turned off on this machine"
    view |> element("#setting-awake-page") |> render_click()
    assert render(view) =~ "--no-awake"
    refute has_element?(view, "#awake-change")
  end

  test "a system with no way says so, with no switch", ctx do
    attach(ctx, Map.put(@available, "awake", "unsupported"))
    view = page(ctx.conn, ctx)
    assert row(view) =~ "Stay awake Not available on this system"
    view |> element("#setting-awake-page") |> render_click()
    refute has_element?(view, "#awake-change")
  end

  test "a runner from before it says nothing: no row, and it is sent nothing", ctx do
    attach(ctx, Map.delete(@available, "awake"))
    refute_receive {:send, {:set_awake, _}}, 100
    view = page(ctx.conn, ctx)
    refute has_element?(view, "#stay-awake")

    :ok = Machines.set_awake(ctx.mac.id, false, owner())
    refute_receive {:send, {:set_awake, _}}, 100
  end

  test "no row while the machine is not linked", ctx do
    view = page(ctx.conn, ctx)
    refute has_element?(view, "#stay-awake")
  end

  test "a member sees it and cannot change it", ctx do
    attach(ctx, @available)
    member = Loopyard.TestSession.conn(build_conn(), "Morgan", "member")
    view = page(member, ctx)
    assert row(view) =~ "Stay awake On"
    view |> element("#setting-awake-page") |> render_click()
    refute has_element?(view, "#awake-change")
    assert render(view) =~ "Only an owner changes this."

    # And the event alone changes nothing.
    render_click(view, "awake", %{"id" => ctx.mac.id, "on" => "false"})
    assert Machines.get(ctx.mac.id).awake == true

    {person, _device, _} = Loopyard.TestSession.device("Morgan", "member")
    assert {:error, _} = Machines.set_awake(ctx.mac.id, false, person)
  end

  test "Add a machine's other command can leave staying awake out", ctx do
    {:ok, view, _} = live(get(ctx.conn, "https://www.example.com:4040/machines/new"))

    view
    |> element("#join-without")
    |> render_change(%{"without" => ["", "awake"]})

    assert view |> element("#join-line") |> render() =~ "| bash -s -- --no-awake"
    assert view |> element("#join-without-line") |> render() |> text() =~ "staying awake"
  end

  test "what it says has no long dashes", ctx do
    for services <- ["available", "refused", "unsupported"], awake <- [true, false] do
      words =
        LoopyardWeb.MachinesLive.awake_words(%{
          machine: %{ctx.mac | awake: awake},
          attached: true,
          facts: %{"services" => %{"awake" => services}}
        })

      refute words.value <> words.detail =~ "—"
    end
  end
end
