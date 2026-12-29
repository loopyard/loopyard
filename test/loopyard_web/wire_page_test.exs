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
    {:ok, view, _html} = live(conn, "/machines/#{id}/connection")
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

  # It answers `Tether.info/1` as a quiet TLS connection would, from
  # 10.0.1.77, and `Tether.streams/1` with `streams` (as the connection's
  # process says it: what each was opened with as its bytes), or a
  # connection too busy to say.
  defp connection(over \\ %{}, streams \\ []), do: spawn(fn -> answer(over, streams) end)

  defp answer(over, streams) do
    receive do
      {:"$gen_call", from, :info} ->
        GenServer.reply(
          from,
          Map.merge(
            %{
              link: :tls,
              address: {{10, 0, 1, 77}, 50_123},
              tls: %{version: :"tlsv1.3", cipher: "TLS_AES_256_GCM_SHA384"},
              revision: 6,
              quiet_ms: 500,
              rtt_ms: 9,
              answered_ms: 4_000,
              unanswered_pings: 0,
              bytes_in: 1_000,
              bytes_out: 2_000,
              unacknowledged: 0,
              cast_window: %{casts: 50_000, bytes: 1},
              unhandled: 0,
              send_queue: 0,
              pending: 0
            },
            over
          )
        )

        answer(over, streams)

      {:"$gen_call", from, :streams} ->
        GenServer.reply(
          from,
          case streams do
            :busy ->
              {:error, :timeout}

            list ->
              {:streams, Enum.map(list, &%{&1 | open: as_said(&1.open)})}
          end
        )

        answer(over, streams)
    end
  end

  defp as_said(open) do
    {:ok, bytes} = Tether.Codec.say(open)
    bytes
  end

  defp stream(id, open, over \\ %{}) do
    Map.merge(
      %{
        id: id,
        open: open,
        name: elem(open, 0),
        side: :accepted,
        open_ms: 12_000,
        bytes_in: 5_000_000,
        bytes_out: 300,
        window: 2_097_152,
        unread: 0,
        room: 2_097_152,
        credit: 2_097_152,
        credit_wait_ms: nil
      },
      over
    )
  end

  defp up(id, which, via, over \\ %{}, streams \\ []) do
    pid = connection(over, streams)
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
    assert words =~ "Direct, from 127.0.0.1"
    # The session's own version and cipher, as Tether read them.
    assert words =~ ~r/TLS 1\.3, TLS_[A-Z0-9_]+, Tether revision 6/
    assert words =~ "Round trip"
    assert words =~ "Received"
    assert words =~ "None in the last day"
    assert words =~ "Streams on the machine link None open."
    assert words =~ "Up, direct"
    # Calm at rest: no warning or trouble colour anywhere in it.
    refute html =~ "brand-amber"
    refute html =~ "brand-rose"
  end

  test "secured: the TLS session's version and cipher; the address Tether saw", ctx do
    id = machine().id
    up(id, :machine, :direct)
    words = text(wire(ctx.conn, id))
    assert words =~ "Direct, from 10.0.1.77"
    assert words =~ "TLS 1.3, TLS_AES_256_GCM_SHA384, Tether revision 6"
    assert words =~ ~r"last answered 4(\.\d)? s ago"
    assert words =~ ~r/Healthy ?, up for .*, last round trip 4(\.\d)? s ago/
  end

  test "on this Mac: through its socket file, no TLS, said so", ctx do
    id = machine().id
    up(id, :machine, :local, %{link: :local, tls: nil, address: nil})
    words = text(wire(ctx.conn, id))
    assert words =~ "On this Mac, through its socket file: no TLS. Tether revision 6"
    refute words =~ "TLS 1.3"
  end

  test "every open stream is a row of its own, of any kind, with its bytes and its wait",
       ctx do
    id = machine().id

    up(id, :machine, :direct, %{}, [
      stream(1, {:port, "nobody.1", 3000}),
      stream(3, {:service, "shell", "t1", %{rows: 40, cols: 100}}, %{
        open_ms: 2_000,
        bytes_in: 40,
        bytes_out: 90_000
      }),
      stream(5, {:service, "screen", "s1"}, %{credit_wait_ms: 20_000})
    ])

    html = wire(ctx.conn, id)
    words = text(html)
    assert words =~ "Port 3000"
    assert words =~ "5.0 MB"
    assert words =~ "Terminal"
    assert words =~ "90 KB"
    assert words =~ "Screen"
    # Held up on credit here for 20 s: said, in the warning colour.
    assert words =~ "Waiting here for 20 s"
    assert html =~ "brand-amber"
    refute words =~ "Counted by kind"
  end

  test "a machine on the program before: its report lacks the new facts, and the page still says what it can",
       ctx do
    id = machine().id
    # The connection here cannot list its streams (too busy), and the
    # machine's report is the shape an older runner sends: no pings, and
    # only the streams its pumps counted.
    up(id, :machine, :direct, %{}, :busy)

    WireWatch.remote(id, %{
      "machine" => %{"rtt_ms" => 30, "bytes_in" => 10, "bytes_out" => 20, "messages" => 4},
      "kernel" => %{"rtt_ms" => 25, "at" => 1_800_000_000},
      "streams" => [
        %{
          "id" => 9,
          "kind" => "port",
          "about" => ["nobody.1", 3000],
          "age_ms" => 1_000,
          "in" => 1,
          "out" => 2,
          "waiting_ms" => 0
        }
      ]
    })

    for _ <- 1..3, do: :ok = WireWatch.sample()
    assert %{state: :up, streams: nil} = WireWatch.get(id, :machine)

    # Streams by kind, as before, from what telemetry counted here.
    :telemetry.execute(
      [:tether, :stream, :open],
      %{count: 1},
      %{role: :server, name: Loopyard.Wire.Shapes.protocol(), id: id, open: :port, stream: 9}
    )

    words = text(wire(ctx.conn, id))
    assert words =~ "Healthy"
    assert words =~ "30 ms at the machine"
    assert words =~ "1 port stream"
    assert words =~ "Counted by kind"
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
