defmodule Loopyard.RemoteReviewFableTest do
  # Red tests from a review of remote access. Each one names what should hold.
  use ExUnit.Case, async: false

  import Phoenix.ConnTest

  alias Loopyard.TestSession
  alias LoopyardWeb.Relayed

  @endpoint LoopyardWeb.Endpoint
  @safari "Mozilla/5.0 (Macintosh) Version/18.0 Safari/605.1.15"

  # A browser that was signed in through the relay while browser access was
  # on keeps its session after the owner turns browser access off: the
  # front door (`gate` in the router) never asks `Remote.browser?/1`, only
  # the sign-in pages do. Off should mean no browser is let in there.
  test "a browser session through the relay stops working once browser access is off" do
    refute Loopyard.Remote.browsers?()

    conn =
      build_conn()
      |> TestSession.conn()
      |> Relayed.mark()
      |> Plug.Conn.put_req_header("user-agent", @safari)
      |> get("/settings")

    assert redirected_to(conn) =~ "/welcome"
  end

  # The relay chooses the origin it reports, and `Loopyard.Remote` files
  # its host as "the relay's name" without checking it. A relay that says
  # `https://localhost` makes every browser on this machine look relayed,
  # so `loopyard open`'s link (the way back in) is turned away.
  test "the way back in on this machine works whatever host the relay reported" do
    :persistent_term.put({Loopyard.Remote, :host}, "localhost")
    on_exit(fn -> :persistent_term.erase({Loopyard.Remote, :host}) end)

    code = Loopyard.Links.mint("person", %{}, 600_000)

    url = "http://localhost/join/#{code}"

    conn =
      build_conn(:get, url)
      |> Plug.Conn.put_req_header("user-agent", @safari)
      |> get(url)

    refute redirected_to_welcome?(conn)
  end

  defp redirected_to_welcome?(conn),
    do: conn.status in 300..399 and Plug.Conn.get_resp_header(conn, "location") == ["/welcome"]

  # A relay that accepts the claim and drops the link at once: the client
  # resets its backoff on every success, so it reconnects every 500 ms
  # forever (and broadcasts a status change each time).
  test "a relay link that drops right after attaching is not redialled every half second" do
    dir = Path.join(System.tmp_dir!(), "fable-relay-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf(dir) end)
    relay = Relay.Key.ensure!(dir)

    {:ok, listen} =
      :ssl.listen(0, [
        :binary,
        packet: 4,
        active: false,
        reuseaddr: true,
        certfile: String.to_charlist(relay.certfile),
        keyfile: String.to_charlist(relay.keyfile)
      ])

    {:ok, {_, port}} = :ssl.sockname(listen)
    test = self()
    spawn_link(fn -> flap(listen, test) end)

    server = Relay.Key.ensure!(Path.join(dir, "server"))

    {:ok, _client} =
      Relay.Client.start_link(
        process_name: :fable_client,
        relay: {~c"127.0.0.1", port},
        relay_pin: Relay.Key.pin(relay.cert),
        name: "fable",
        key: server.key,
        cert: server.cert,
        target: {{127, 0, 0, 1}, 1}
      )

    Process.sleep(3_000)
    attaches = count(0)
    # 500, 1000, 2000 ms apart would be at most three in three seconds.
    assert attaches <= 3, "attached #{attaches} times in 3s"
  end

  defp flap(listen, test) do
    with {:ok, socket} <- :ssl.transport_accept(listen),
         {:ok, socket} <- :ssl.handshake(socket, 5_000) do
      {:ok, _control} = :ssl.recv(socket, 0, 5_000)
      :ssl.send(socket, Jason.encode!(%{nonce: Base.encode64(:crypto.strong_rand_bytes(16))}))
      {:ok, _claim} = :ssl.recv(socket, 0, 5_000)
      :ssl.send(socket, Jason.encode!(%{ok: true, origin: "https://fable.localhost"}))
      send(test, :attached)
      :ssl.close(socket)
    end

    flap(listen, test)
  end

  defp count(n) do
    receive do
      :attached -> count(n + 1)
    after
      0 -> n
    end
  end
end
