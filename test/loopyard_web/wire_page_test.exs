defmodule LoopyardWeb.WirePageTest do
  # The Wire section of a machine's page in each state of its links: up
  # and direct (the test machine's real runner link), through the relay,
  # down, and the kernel link down while the machine link is up. Owners
  # and members see the same, and nothing secret is in it.
  use Loopyard.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Loopyard.WireWatch

  @endpoint LoopyardWeb.Endpoint

  defp wire(conn, id) do
    {:ok, view, _html} = live(conn, "/machines/#{id}")
    child = find_live_child(view, "machine-wire-" <> id)
    assert child, "the Wire section's own view"
    render(child)
  end

  defp text(html),
    do:
      html
      |> String.replace(~r/<[^>]*>/, " ")
      |> String.replace("&#39;", "'")
      |> String.split()
      |> Enum.join(" ")

  # A machine with no runner, and a stand-in for a connection of its.
  defp machine do
    {machine, _link} = joined("wire-#{System.unique_integer([:positive])}")
    on_exit(fn -> Machines.remove(machine.id) end)
    machine
  end

  # It answers `Tether.info/1` as a quiet TLS connection would.
  defp connection, do: spawn(fn -> answer() end)

  defp answer do
    receive do
      {:"$gen_call", from, :info} ->
        GenServer.reply(from, %{
          link: :tls,
          revision: 6,
          quiet_ms: 500,
          rtt_ms: 9,
          bytes_in: 1_000,
          bytes_out: 2_000,
          unacknowledged: 0,
          cast_window: %{casts: 50_000, bytes: 1},
          unhandled: 0,
          send_queue: 0,
          pending: 0
        })

        answer()
    end
  end

  defp up(id, which, via) do
    pid = connection()
    WireWatch.up(id, which, pid, via)
    :ok = WireWatch.sample()
    pid
  end

  defp down(id, which, pid) do
    Process.exit(pid, :kill)
    eventually(fn -> match?(%{state: :down}, WireWatch.get(id, which)) end)
  end

  setup do
    {:ok, conn: Loopyard.TestSession.conn(build_conn())}
  end

  test "up and direct: healthy, how it is carried and secured, its figures", ctx do
    eventually(fn -> WireWatch.get(ctx.machine.id, :machine) end)
    :ok = WireWatch.sample()
    html = wire(ctx.conn, ctx.machine.id)
    words = text(html)

    assert words =~ ~r/Healthy ?, up for/
    assert words =~ "Messages waiting None (room for 50,000)"
    assert words =~ "Machine link"
    assert words =~ "Up for"
    assert words =~ "Direct"
    assert words =~ "TLS 1.3, Tether revision"
    assert words =~ "Round trip"
    assert words =~ "Received"
    assert words =~ "None in the last day"
    assert words =~ "Streams on the machine link None open."
    assert words =~ "Up, direct"
    # Calm at rest: no warning or trouble colour anywhere in it.
    refute html =~ "brand-amber"
    refute html =~ "brand-rose"
  end

  test "through the relay", ctx do
    id = machine().id
    up(id, :machine, :relayed)
    words = text(wire(ctx.conn, id))
    assert words =~ "Through the relay"
    assert words =~ "Up, through the relay"
  end

  test "down: said at the top, in the trouble colour, with when it was last heard", ctx do
    id = machine().id
    pid = up(id, :machine, :direct)
    down(id, :machine, pid)
    html = wire(ctx.conn, id)
    words = text(html)

    assert words =~ "The machine link is down. Last heard"
    assert words =~ "Down for"
    assert html =~ "brand-rose"
    # Nothing is drawn for a link that is down but what happened.
    refute words =~ "Round trip"
    assert words =~ "Lately"
    assert words =~ "Down"
  end

  test "the kernel link down while the machine link is up", ctx do
    id = machine().id
    up(id, :machine, :direct)
    kernel = up(id, :kernel, :direct)
    down(id, :kernel, kernel)
    words = text(wire(ctx.conn, id))

    assert words =~ "The kernel link is down. Last heard"
    assert words =~ "Kernel link"
  end

  test "a machine whose link has not been up says so", ctx do
    id = machine().id
    words = text(wire(ctx.conn, id))
    assert words =~ "Not linked since Loopyard started"
  end

  test "unsteady: said in the warning colour at the top, and a word on the machine's row",
       ctx do
    id = machine().id
    up(id, :machine, :direct)
    assert WireWatch.word(id) == nil

    # The machine says its round trips take two seconds: three samples on.
    WireWatch.remote(id, %{"machine" => %{"rtt_ms" => 2_000}, "streams" => []})
    for _ <- 1..3, do: :ok = WireWatch.sample()

    assert %{state: :degraded, why: "Slow: round trip 2 s"} = WireWatch.get(id, :machine)
    html = wire(ctx.conn, id)
    assert text(html) =~ "Slow: round trip 2 s"
    assert html =~ "brand-amber"
    assert WireWatch.word(id) == "link unsteady"
  end

  test "the list of machines says nothing of a link that is well", ctx do
    eventually(fn -> WireWatch.get(ctx.machine.id, :machine) end)
    {:ok, _view, html} = live(ctx.conn, "/machines")
    assert html =~ "machine-" <> ctx.machine.id
    refute html =~ "machine-wire-word-"
  end

  test "a member sees it, and nothing secret is in it", ctx do
    eventually(fn -> WireWatch.get(ctx.machine.id, :machine) end)
    :ok = WireWatch.sample()
    member = Loopyard.TestSession.conn(build_conn(), "Ana", "member")
    html = wire(member, ctx.machine.id)

    assert text(html) =~ "Machine link"
    machine = Machines.get(ctx.machine.id)

    for secret <-
          [Loopyard.ServerKey.pin(), machine.key, Machines.local_token(), ctx.link[:key][:key]],
        is_binary(secret),
        byte_size(secret) > 8 do
      refute html =~ secret
    end

    refute html =~ "BEGIN"
  end
end
