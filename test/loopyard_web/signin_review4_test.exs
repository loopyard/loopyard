defmodule LoopyardWeb.SigninReview4Test do
  @moduledoc """
  From a fourth review of signing in: the Allow kept for a page coming
  back, "this computer" judged by the Host header, and the port lock
  against a server bound to an IPv6 address.
  """
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Loopyard.{Pairing, TestSession}

  @endpoint LoopyardWeb.Endpoint

  defp unique(name), do: "#{name} #{System.unique_integer([:positive])}"

  defp digits(html) do
    [_, shown] = Regex.run(~r/aria-label="Code (\d{3} \d{3})"/, html)
    String.replace(shown, " ", "")
  end

  test "a copy of the session opening /welcome after the Allow is not handed the sign-in code" do
    Process.flag(:trap_exit, true)
    {person, _device, secret} = TestSession.device(unique("Ana"), "owner")
    owner = Plug.Test.init_test_session(build_conn(), %{"device" => secret})
    {:ok, add, _} = live(owner, "/devices/new?with=browser")
    [_, code] = Regex.run(~r"/join/([\w-]{40,})", add |> element("#made-qr") |> render())

    victim = get(build_conn(), "/welcome?ask=#{code}")
    {:ok, mine, html} = live(victim)
    my_digits = digits(html)

    # The device's own page is open and is told at once.
    :ok = Pairing.allow(my_digits, person)
    assert render(mine) =~ ~s(id="welcome-paired")

    # A copy of the session cookie, opening a fresh page within the minute.
    {:ok, _thief, html} = live(recycle(victim), "/welcome")

    refute html =~ ~s(id="welcome-paired"),
           "the Allow was kept for a page 'coming back' although the device's page was alive and got it"
  end

  test "a stranger saying Host: localhost over https is not treated as this computer" do
    conn = %{build_conn() | remote_ip: {192, 168, 1, 77}}
    html = conn |> get("https://localhost:4040/welcome/trouble") |> html_response(200)

    refute html =~ "--home",
           "the server's home folder is shown to a stranger who only wrote Host: localhost"
  end

  test "the port lock leaves [::1] free for a server bound to IPv6" do
    port = 46_000 + :rand.uniform(1_000)
    :ok = Loopyard.PortLock.hold(port, {0, 0, 0, 0, 0, 0, 0, 0})

    try do
      assert Loopyard.Application.free({0, 0, 0, 0, 0, 0, 0, 1}, port) == :ok,
             "--bind ::1 (or the loopback listener of --bind ::) is refused by the server's own lock"
    after
      Loopyard.PortLock.release(port)
    end
  end
end
