defmodule LoopyardWeb.ScreenSocketTest do
  # The screen's entry for a front end that is not on this Mac (the Mac
  # app bridges it to a listener of its own): a real WebSocket to the
  # test server's real listener, signed in by a page's session cookie and
  # CSRF token, carrying RFB to a stand-in for Screen Sharing through the
  # test machine's real runner.
  use Loopyard.Case, async: false

  import Phoenix.ConnTest

  alias Loopyard.{People, RfbStandIn, Screens, TestSession}

  @endpoint LoopyardWeb.Endpoint

  setup do
    {port, pid} = RfbStandIn.start()
    Application.put_env(:loopyard_runner, :machine_ports, %{"screen" => port})
    LoopyardRunner.MachinePort.forget("screen")

    on_exit(fn ->
      Process.exit(pid, :kill)
      Application.delete_env(:loopyard_runner, :machine_ports)
      LoopyardRunner.MachinePort.forget("screen")
    end)

    :ok
  end

  # A page's session cookie and CSRF token, as a page signed in as a
  # device of `name` has them.
  defp page(ctx, name, role) do
    {person, device, secret} = TestSession.device(name, role)

    conn =
      build_conn()
      |> Plug.Test.init_test_session(%{"device" => secret})
      |> get("/machines/#{ctx.machine.id}")

    [_, token] =
      Regex.run(~r/<meta name="csrf-token" content="([^"]+)"/, html_response(conn, 200))

    cookie = conn.resp_cookies[LoopyardWeb.Session.name(:http)].value
    %{cookie: cookie, token: token, person: person, device: device}
  end

  # The upgrade, by hand: the answer's status and the socket.
  defp upgrade(query, cookie) do
    port = Application.get_env(:loopyard, :port)
    {:ok, socket} = :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false])
    key = Base.encode64(:crypto.strong_rand_bytes(16))

    :ok =
      :gen_tcp.send(
        socket,
        "GET /screen/websocket?#{URI.encode_query(query)} HTTP/1.1\r\n" <>
          "Host: localhost:#{port}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n" <>
          "Sec-WebSocket-Key: #{key}\r\nSec-WebSocket-Version: 13\r\n" <>
          if(cookie, do: "Cookie: #{LoopyardWeb.Session.name(:http)}=#{cookie}\r\n", else: "") <>
          "\r\n"
      )

    {head, rest} = answer_head(socket, "")
    [status | _] = String.split(head, "\r\n")
    {status, socket, rest}
  end

  defp answer_head(socket, acc) do
    case :binary.split(acc, "\r\n\r\n") do
      [head, rest] ->
        {head, rest}

      [_] ->
        {:ok, more} = :gen_tcp.recv(socket, 0, 10_000)
        answer_head(socket, acc <> more)
    end
  end

  # A client's frame: masked, as a client must.
  defp send_frame(socket, opcode, payload) do
    mask = :crypto.strong_rand_bytes(4)
    size = byte_size(payload)

    len =
      cond do
        size < 126 -> <<1::1, size::7>>
        size < 65_536 -> <<1::1, 126::7, size::16>>
        true -> <<1::1, 127::7, size::64>>
      end

    :ok = :gen_tcp.send(socket, [<<1::1, 0::3, opcode::4>>, len, mask, masked(payload, mask)])
  end

  defp masked(payload, <<a, b, c, d>>) do
    for {byte, i} <- Enum.with_index(:binary.bin_to_list(payload)),
        into: <<>>,
        do: <<Bitwise.bxor(byte, Enum.at([a, b, c, d], rem(i, 4)))>>
  end

  # The server's next frame: `{opcode, payload}` (1 text, 2 binary, 8 close).
  defp frame(socket, buffer) do
    case parse(buffer) do
      {:ok, frame, rest} ->
        {frame, rest}

      :more ->
        case :gen_tcp.recv(socket, 0, 15_000) do
          {:ok, more} -> frame(socket, buffer <> more)
          {:error, why} -> {{:error, why}, ""}
        end
    end
  end

  defp parse(<<_::4, op::4, 0::1, 126::7, n::16, p::binary-size(n), rest::binary>>),
    do: {:ok, {op, p}, rest}

  defp parse(<<_::4, op::4, 0::1, 127::7, n::64, p::binary-size(n), rest::binary>>),
    do: {:ok, {op, p}, rest}

  defp parse(<<_::4, op::4, 0::1, n::7, p::binary-size(n), rest::binary>>) when n < 126,
    do: {:ok, {op, p}, rest}

  defp parse(_), do: :more

  # Binary frames until `n` bytes came.
  defp bytes(socket, buffer, n, acc \\ "") do
    if byte_size(acc) >= n do
      {acc, buffer}
    else
      case frame(socket, buffer) do
        {{2, p}, rest} -> bytes(socket, rest, n, acc <> p)
        {other, _} -> flunk("#{inspect(other)} after #{byte_size(acc)} bytes")
      end
    end
  end

  test "an owner's screen: opened, RFB both ways intact, closed by the viewer", ctx do
    p = page(ctx, "Socket owner", "owner")
    {status, ws, rest} = upgrade(%{machine: ctx.machine.id, _csrf_token: p.token}, p.cookie)
    assert status =~ "101"

    {{1, json}, rest} = frame(ws, rest)
    assert Jason.decode!(json) == %{"opened" => ctx.machine.name}
    {banner, rest} = bytes(ws, rest, 12)
    assert banner == RfbStandIn.banner()

    payload = "RFB 003.008\n" <> :crypto.strong_rand_bytes(150_000) <> <<0, 255, 0>>
    send_frame(ws, 2, payload)
    {echoed, _rest} = bytes(ws, rest, byte_size(payload))
    assert echoed == payload
    assert Screens.count(ctx.machine.id) == 1

    :gen_tcp.close(ws)
    eventually(fn -> Screens.count(ctx.machine.id) == 0 end, "the screen ending with its socket")
  end

  test "only binary frames reach the machine: a text frame is dropped unread", ctx do
    p = page(ctx, "Socket owner", "owner")
    {_, ws, rest} = upgrade(%{machine: ctx.machine.id, _csrf_token: p.token}, p.cookie)
    {{1, _opened}, rest} = frame(ws, rest)
    {_, rest} = bytes(ws, rest, 12)
    [%{id: id}] = Screens.list() |> Enum.filter(&(&1.machine == ctx.machine.id))
    [{session, _}] = Registry.lookup(Loopyard.Screens.Registry, id)
    :erlang.trace(session, true, [:receive])

    # What a viewer might wrongly send as text (a password, say) goes
    # nowhere: the echo brings back only the binary frame after it.
    secret = "hunter2-#{System.unique_integer([:positive])}"
    send_frame(ws, 1, Jason.encode!(%{"password" => secret}))
    send_frame(ws, 2, "after")
    {echoed, _} = bytes(ws, rest, 5)
    assert echoed == "after"

    # The session got the bytes as an opaque binary and nothing else from
    # the viewer: no map, no text frame, no field.
    received = traced(session, [])
    :erlang.trace(session, false, [:receive])
    from_viewer = for {:"$gen_cast", {:in, _pid, bytes}} <- received, do: bytes
    assert from_viewer == ["after"]
    refute inspect(received, limit: :infinity) =~ secret
    :gen_tcp.close(ws)
  end

  defp traced(pid, acc) do
    receive do
      {:trace, ^pid, :receive, message} -> traced(pid, [message | acc])
    after
      300 -> Enum.reverse(acc)
    end
  end

  test "no session, a wrong CSRF token, or no machine: refused before the upgrade", ctx do
    p = page(ctx, "Socket owner", "owner")

    for {query, cookie} <- [
          {%{machine: ctx.machine.id, _csrf_token: p.token}, nil},
          {%{machine: ctx.machine.id, _csrf_token: "forged"}, p.cookie},
          {%{machine: ctx.machine.id}, p.cookie},
          {%{_csrf_token: p.token}, p.cookie}
        ] do
      {status, ws, _} = upgrade(query, cookie)
      assert status =~ "403", "#{inspect(query)} with cookie #{cookie != nil}: #{status}"
      :gen_tcp.close(ws)
    end

    assert Screens.count(ctx.machine.id) == 0
  end

  test "a member is refused with words, and nothing reaches the machine", ctx do
    p = page(ctx, "Socket member", "member")
    {status, ws, rest} = upgrade(%{machine: ctx.machine.id, _csrf_token: p.token}, p.cookie)
    assert status =~ "101"
    {{1, json}, rest} = frame(ws, rest)
    assert Jason.decode!(json) == %{"refused" => "Only an owner opens a machine's screen."}
    assert {{8, _}, _} = frame(ws, rest)
    assert Screens.count(ctx.machine.id) == 0
  end

  test "the gate closing ends it with words: the switch, then signing out", ctx do
    p = page(ctx, "Socket owner", "owner")
    {_, ws, rest} = upgrade(%{machine: ctx.machine.id, _csrf_token: p.token}, p.cookie)
    {{1, _opened}, rest} = frame(ws, rest)
    {_, rest} = bytes(ws, rest, 12)

    :ok = Machines.set_screen(ctx.machine.id, false, owner())
    on_exit(fn -> Machines.set_screen(ctx.machine.id, true, owner()) end)
    {{1, json}, rest} = frame(ws, rest)
    assert Jason.decode!(json)["ended"] =~ "turned off for #{ctx.machine.name}"
    assert {{8, _}, _} = frame(ws, rest)
    :ok = Machines.set_screen(ctx.machine.id, true, owner())

    {_, ws, rest} = upgrade(%{machine: ctx.machine.id, _csrf_token: p.token}, p.cookie)
    {{1, _opened}, rest} = frame(ws, rest)
    {_, rest} = bytes(ws, rest, 12)
    People.remove_device(p.device.id)
    {{1, json}, _rest} = frame(ws, rest)
    assert Jason.decode!(json) == %{"ended" => "This device was signed out."}
    eventually(fn -> Screens.count(ctx.machine.id) == 0 end)
  end
end
