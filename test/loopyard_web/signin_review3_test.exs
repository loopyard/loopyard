defmodule LoopyardWeb.SigninReview3Test do
  @moduledoc """
  From a third review of signing in: the session cookie over https, a copy
  of a waiting device's session, and a card coming back with its page.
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

  test "the session cookie is Secure over https (it carries the device secret and the ticket)" do
    conn = get(build_conn(), "https://localhost:4040/welcome")

    cookie =
      conn
      |> Plug.Conn.get_resp_header("set-cookie")
      |> Enum.find(&String.starts_with?(&1, "_loopyard2"))

    assert cookie,
           "no session cookie set: #{inspect(Plug.Conn.get_resp_header(conn, "set-cookie"))}"

    assert cookie =~ ~r/;\s*secure/i,
           "session cookie sent in the clear to any http port: #{cookie}"
  end

  test "a copy of a waiting device's session takes its Allow: the owner sees matching digits" do
    Process.flag(:trap_exit, true)
    {person, _device, secret} = TestSession.device(unique("Ana"), "owner")
    owner = Plug.Test.init_test_session(build_conn(), %{"device" => secret})
    {:ok, add, _} = live(owner, "/devices/new?with=browser")
    [_, code] = Regex.run(~r"/join/([\w-]{40,})", add |> element("#made-qr") |> render())

    victim = get(build_conn(), "/welcome?ask=#{code}")
    {:ok, mine, html} = live(victim)
    my_digits = digits(html)

    # Someone who copied the session cookie (sniffed, say) opens /welcome
    # with it while the device's own page is open: they are not shown its
    # code, and asking gets them a code of their own.
    {:ok, thief, html} = live(recycle(victim), "/welcome")
    refute html =~ ~s(id="welcome-digits")
    refute digits(thief |> element("#welcome-start") |> render_click()) == my_digits

    # The owner compares the victim's screen with the card: same digits. Allow.
    :ok = Pairing.allow(my_digits, person)

    refute render(thief) =~ ~s(id="welcome-paired"),
           "the copy of the session was let in by an Allow meant for the device in hand"

    assert render(mine) =~ ~s(id="welcome-paired")
  end

  test "a browser's card stays on Add a device when its page reconnects" do
    Process.flag(:trap_exit, true)
    {_person, _device, secret} = TestSession.device(unique("Bo"), "owner")
    owner = Plug.Test.init_test_session(build_conn(), %{"device" => secret})
    {:ok, add, _} = live(owner, "/devices/new?with=browser")
    [_, code] = Regex.run(~r"/join/([\w-]{40,})", add |> element("#made-qr") |> render())

    page = get(build_conn(), "/welcome?ask=#{code}")
    {:ok, waiting, html} = live(page)
    d = digits(html)
    Process.sleep(50)
    assert render(add) =~ String.slice(d, 0, 3)

    # The phone locks; its page joins again when it wakes (same URL).
    Process.exit(waiting.pid, :kill)
    Process.sleep(50)
    {:ok, _again, html} = live(recycle(page), "/welcome?ask=#{code}")
    assert digits(html) == d
    Process.sleep(50)

    assert render(add) =~ String.slice(d, 0, 3),
           "the device still shows its code, but its card left Add a device"
  end
end
