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

  test "a member's join is refused with words, and no shell starts", ctx do
    _channel = joined_as("Morgan", "member", ctx)
    assert_push "refused", %{"text" => "Only an owner opens a terminal."}, 5_000
    assert Loopyard.Terminals.count(ctx.machine.id) == 0
  end
end
