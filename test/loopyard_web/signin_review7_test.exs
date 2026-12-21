defmodule LoopyardWeb.SigninReview7Test do
  @moduledoc """
  From a seventh review, walked end to end: a WebSocket through a
  forwarded port outliving its device's sign-out, closed sign-in pages
  holding every waiting place. (A home restored from a backup is as it
  was that day, links and signed-out devices included: `plans/getting-in.md`
  says so; nothing in the home can tell that it was restored.)
  """
  use ExUnit.Case, async: false

  alias Loopyard.{Pairing, People}
  alias Loopyard.Ports.Door

  defp install, do: "5161A111-#{System.unique_integer([:positive])}-4B7E-9E63"

  defp pass_cookie do
    case Application.get_env(:loopyard, :port, 4040) do
      4040 -> "_loopyard_pass"
      port -> "_loopyard_pass_#{port}"
    end
  end

  test "signing a device out closes the WebSocket it has open through a forwarded port" do
    {person, device, _secret} = Loopyard.TestSession.device("Review7 #{System.unique_integer()}")
    id = install()
    People.installed(device, id)
    device = People.device(device.id)
    pass = People.pass_for(device)

    # The dev server: echoes what it is sent after the request's head.
    forward = fn far ->
      echo =
        spawn(fn ->
          receive do
            :go -> :ok
          end

          loop = fn loop ->
            case :gen_tcp.recv(far, 0) do
              {:ok, data} ->
                # Drop the request's head; echo the rest.
                rest =
                  case :binary.split(data, "\r\n\r\n") do
                    [_head, rest] -> if(data =~ "HTTP/1.1", do: rest, else: data)
                    _ -> if(data =~ "HTTP/1.1", do: "", else: data)
                  end

                if rest != "", do: :gen_tcp.send(far, rest)
                loop.(loop)

              _ ->
                :ok
            end
          end

          loop.(loop)
        end)

      :ok = :gen_tcp.controlling_process(far, echo)
      send(echo, :go)
      :ok
    end

    # The visitor's side of the forwarded port, through the door.
    {:ok, door_listener} = :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false])
    {:ok, door_port} = :inet.port(door_listener)

    spawn(fn ->
      {:ok, client} = :gen_tcp.accept(door_listener, 5_000)
      Door.run(client, forward)
    end)

    {:ok, visitor} = :gen_tcp.connect({127, 0, 0, 1}, door_port, [:binary, active: false])

    :ok =
      :gen_tcp.send(
        visitor,
        "GET /hmr HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n" <>
          "Cookie: #{pass_cookie()}=k.#{pass}; _loopyard_install=#{id}\r\n\r\n"
      )

    Process.sleep(200)
    :ok = :gen_tcp.send(visitor, "ping")
    assert {:ok, "ping"} = :gen_tcp.recv(visitor, 0, 5_000), "the tunnel never opened"

    # The owner signs the device out on the People page.
    People.remove_device(device.id)
    Process.sleep(300)

    :gen_tcp.send(visitor, "still")

    refute match?({:ok, _}, :gen_tcp.recv(visitor, 0, 1_000)),
           "#{person.name}'s signed-out device still talks to the dev server through the door"
  end

  test "sign-in pages that have closed do not keep a device arriving now from asking" do
    # A stranger on the network: Connect, then close the page, from a few
    # addresses. Each request keeps its place for five minutes.
    dead = fn -> spawn(fn -> :ok end) end

    asked =
      for n <- 1..5, i <- 1..10 do
        pid = dead.()
        info = %{name: "curl on device", kind: "computer", ip: "192.168.1.#{100 + n}"}

        case Pairing.request(pid, info, "ticket-#{n}-#{i}-#{System.unique_integer()}", "p#{i}") do
          {:ok, digits} -> digits
          :busy -> nil
        end
      end

    try do
      Process.sleep(100)
      page = spawn(fn -> Process.sleep(:infinity) end)
      ipad = %{name: "Loopyard app on iPad", kind: "tablet", ip: "192.168.1.20", via: :app}

      answer = Pairing.request(page, ipad, "ipad-ticket", "ipad-page")

      assert match?({:ok, _}, answer),
             "the owner's iPad is told too many devices are waiting, held by pages that closed"

      with {:ok, digits} <- answer, do: Pairing.refuse(digits)
    after
      for d <- asked, d, do: Pairing.refuse(d)
    end
  end
end
