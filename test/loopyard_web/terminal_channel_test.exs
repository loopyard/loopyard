defmodule LoopyardWeb.TerminalChannelTest do
  # The page's leg: the terminal socket signed in by a device, binary
  # frames both ways, the gate asked at open. The test machine's real
  # runner carries the shell.
  use Loopyard.Case, async: false

  import Phoenix.ChannelTest

  alias LoopyardWeb.{TerminalChannel, TerminalSocket}

  @endpoint LoopyardWeb.Endpoint

  defp joined_as(name, role, ctx) do
    {person, device, _} = Loopyard.TestSession.device(name, role)

    {:ok, _, channel} =
      TerminalSocket
      |> socket(nil, %{person_id: person.id, device_id: device.id})
      |> subscribe_and_join(TerminalChannel, "terminal:#{ctx.machine.id}", %{
        "rows" => 24,
        "cols" => 80
      })

    channel
  end

  defp shown(pattern, acc \\ "") do
    if acc =~ pattern do
      acc
    else
      receive do
        %Phoenix.Socket.Message{event: "o", payload: {:binary, bytes}} ->
          shown(pattern, acc <> bytes)
      after
        20_000 -> flunk("no #{inspect(pattern)} in #{inspect(acc)}")
      end
    end
  end

  test "a signed-in device connects; anyone else does not" do
    assert :error = TerminalSocket.connect(%{}, %Phoenix.Socket{}, %{session: %{}})
    assert :error = TerminalSocket.connect(%{}, %Phoenix.Socket{}, %{session: nil})
    {_person, device, secret} = Loopyard.TestSession.device("Pat", "owner")

    assert {:ok, socket} =
             TerminalSocket.connect(%{}, %Phoenix.Socket{}, %{session: %{"device" => secret}})

    # Signing the device out closes the socket by this name.
    assert TerminalSocket.id(socket) == Loopyard.People.socket_id(device.id)
  end

  test "an owner's bytes go both ways as binary frames", ctx do
    channel = joined_as("Pat", "owner", ctx)
    assert_push "opened", %{"id" => _id}, 20_000
    push(channel, "i", {:binary, "echo FRAME-$((5*5))\r"})
    shown(~r/FRAME-25/)
    push(channel, "r", %{"rows" => 33, "cols" => 101})
    Process.sleep(200)
    push(channel, "i", {:binary, "stty size\r"})
    shown(~r/33 101/)
    push(channel, "i", {:binary, "exit 0\r"})
    assert_push "x", %{"status" => 0}, 20_000
  end

  test "after this server restarted, the page's join takes the same shell up from its byte",
       ctx do
    {person, device, _} = Loopyard.TestSession.device("Pat", "owner")
    as = %{person_id: person.id, device_id: device.id}
    topic = "terminal:#{ctx.machine.id}"

    {:ok, _, channel} =
      TerminalSocket
      |> socket(nil, as)
      |> subscribe_and_join(TerminalChannel, topic, %{"rows" => 24, "cols" => 80})

    assert_push "opened", %{"id" => id}, 20_000
    push(channel, "i", {:binary, "echo PID:${$}:; echo ONE-$((1+1))\r"})
    had = shown(~r/ONE-2\r?\n/)
    [_, pid] = Regex.run(~r/PID:(\d+):/, had)

    # The server going: the link first, then the page's socket and the
    # terminal's process with everything else.
    [{session, _}] = Registry.lookup(Loopyard.Terminals.Registry, id)
    stop_supervised!(LoopyardRunner.Link)
    eventually(fn -> not Machines.attached?(ctx.machine.id) end, "the machine going offline")
    Process.unlink(channel.channel_pid)
    Process.exit(channel.channel_pid, :kill)
    :ok = DynamicSupervisor.terminate_child(Loopyard.Terminals.Supervisor, session)
    start_supervised!({LoopyardRunner.Link, ctx.link})

    again = %{"resume" => id, "had" => byte_size(had), "rows" => 24, "cols" => 80}

    assert {:ok, %{"resumed" => true, "from" => from}, channel} =
             TerminalSocket
             |> socket(nil, as)
             |> subscribe_and_join(TerminalChannel, topic, again)

    assert from == byte_size(had)
    push(channel, "i", {:binary, "echo PID:${$}:; echo TWO-$((1+2))\r"})
    more = shown(~r/TWO-3\r?\n/)
    assert [_, ^pid] = Regex.run(~r/PID:(\d+):/, more)
    # Nothing it had already is shown again.
    refute more =~ "ONE-2"

    # A page loaded anew has nothing drawn: it is never handed a terminal
    # this server still has, and opens its own.
    assert {:ok, %{"resumed" => false}, _} =
             TerminalSocket
             |> socket(nil, as)
             |> subscribe_and_join(TerminalChannel, topic, Map.put(again, "fresh", true))

    refute_push "e", _, 300
    push(channel, "i", {:binary, "exit 0\r"})
    assert_push "x", %{"status" => 0}, 20_000
  end

  test "over long-poll, which carries no binary frame to the page, the bytes go as base64", ctx do
    # A page falls back to long-poll by itself when the server is away for
    # a few seconds (a restart): found in a real run, where the terminal
    # came back and drew nothing.
    {person, device, _} = Loopyard.TestSession.device("Pat", "owner")

    {:ok, _, channel} =
      TerminalSocket
      |> socket(nil, %{person_id: person.id, device_id: device.id})
      |> subscribe_and_join(TerminalChannel, "terminal:#{ctx.machine.id}", %{
        "rows" => 24,
        "cols" => 80
      })

    # The test's own transport cannot be joined as another: said after.
    :sys.replace_state(channel.channel_pid, &%{&1 | transport: :longpoll})
    assert_push "opened", %{"id" => _id}, 20_000
    # The prompt may have come before that; from here on it is long-poll.
    Process.sleep(500)
    push(channel, "i", {:binary, "echo POLLED-$((4*4))\r"})

    polled = fn polled, acc ->
      if acc =~ ~r/POLLED-16/ do
        acc
      else
        assert_push "ob", %{"b" => b64}, 20_000
        polled.(polled, acc <> Base.decode64!(b64))
      end
    end

    assert polled.(polled, "") =~ "POLLED-16"
    push(channel, "i", {:binary, "exit 0\r"})
    assert_push "x", %{"status" => 0}, 20_000
  end

  test "a member's join is refused with words, and no shell starts", ctx do
    _channel = joined_as("Morgan", "member", ctx)
    assert_push "refused", %{"text" => "Only an owner opens a terminal."}, 5_000
    assert Loopyard.Terminals.count(ctx.machine.id) == 0
  end
end
