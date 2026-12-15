defmodule LoopyardWeb.SignInTrailTest do
  @moduledoc """
  When a device cannot get in, what happened is there to read afterwards:
  in the sign-in log on the server, and on the Trouble connecting page on
  the device. Neither ever holds what lets anyone in.
  """
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Plug.Conn

  alias Loopyard.{People, SignInLog}

  @endpoint LoopyardWeb.Endpoint
  @app "Mozilla/5.0 (iPhone) LoopyardShell/100"

  defp app(conn), do: put_req_header(conn, "user-agent", @app)
  defp install, do: "5161A111-#{System.unique_integer([:positive])}-4B7E-9E63"

  # Strangers' events are written only so many a minute: start each test
  # with the minute's count at nothing.
  setup do
    SignInLog.new_minute()
  end

  defp lines_since(n), do: SignInLog.tail(10_000) |> Enum.drop(n)

  test "a pass given, let in, missing and refused is each logged, without the pass" do
    before = length(SignInLog.tail(10_000))
    install = install()
    name = "Trail #{System.unique_integer([:positive])}"

    home =
      build_conn()
      |> Loopyard.TestSession.conn(name)
      |> app()
      |> put_req_cookie("_loopyard_install", install)
      |> get("/people/me")

    {cookie, %{value: value}} =
      Enum.find(home.resp_cookies, fn {name, _} -> name =~ "loopyard_pass" end)

    [_key, token] = String.split(value, ".", parts: 2)

    # Elsewhere, by the pass: let in.
    build_conn()
    |> app()
    |> put_req_cookie(cookie, value)
    |> put_req_cookie("_loopyard_install", install)
    |> get("/people/me")

    # Elsewhere, without it: an app allowed here that lost its pass.
    lost =
      build_conn()
      |> app()
      |> put_req_cookie("_loopyard_install", install)
      |> get("/welcome")

    assert get_session(lost, "lost_pass") == true

    # A pass this Loopyard never gave: refused, and left with the app,
    # which is still allowed here.
    refused =
      build_conn()
      |> app()
      |> put_req_cookie(cookie, String.replace(value, token, String.duplicate("x", 43)))
      |> put_req_cookie("_loopyard_install", install)
      |> get("/people/me")

    refute refused.resp_cookies[cookie]

    log = lines_since(before) |> Enum.join("\n")
    assert log =~ ~r/pass-given .*install=#{install}/
    assert log =~ ~r/pass-let-in install=#{install}/
    assert log =~ ~r/pass-missing install=#{install}/
    assert log =~ ~r/pass-refused install=#{install} .*why=unknown-pass/
    refute log =~ token

    # Removing the device is logged too, with its name.
    person = Enum.find(People.list(), &(&1.name == name))
    [device] = Enum.filter(People.devices(person.id), &(&1.install == install))
    People.remove_device(device.id)
    assert lines_since(before) |> Enum.join("\n") =~ ~r/device-removed device=#{device.id}/
  end

  test "the log is this account's only" do
    SignInLog.note("check")
    assert %{mode: mode} = File.stat!(SignInLog.path())
    assert Bitwise.band(mode, 0o077) == 0
  end

  test "in the app the connection at the top is the way to its connection screen and its servers" do
    at = fn build ->
      build_conn()
      |> put_req_header("user-agent", "Mozilla/5.0 (iPhone) LoopyardShell/#{build}")
      |> get("https://10.0.1.77:4040/welcome/trouble")
      |> html_response(200)
    end

    html = at.(136)
    assert html =~ ~s(id="trouble-server-connection" href="loopyard://route?show=connection")
    assert html =~ ~s(id="trouble-server-servers" href="loopyard://route?show=servers")
    # Up top, not folded away with what the Loopyard saw.
    [top, _] = String.split(html, ~s(id="trouble-details"), parts: 2)
    assert top =~ ~s(id="trouble-server")
    refute html =~ "In this app"

    # A build without the servers screen is not given a link that would do nothing.
    old = at.(135)
    refute old =~ "show=servers"
    assert old =~ ~s(id="trouble-server-connection")

    # A browser has no such screens: the card alone.
    browser = build_conn() |> get("/welcome/trouble") |> html_response(200)
    assert browser =~ ~s(id="trouble-server")
    refute browser =~ "loopyard://route"
  end

  test "Trouble connecting says what this Loopyard sees, and the ways back in" do
    install = install()
    name = "Lost #{System.unique_integer([:positive])}"

    # An app allowed here once.
    build_conn()
    |> Loopyard.TestSession.conn(name)
    |> app()
    |> put_req_cookie("_loopyard_install", install)
    |> get("/people/me")

    html =
      build_conn()
      |> app()
      |> put_req_cookie("_loopyard_install", install)
      |> get("https://10.0.1.77:4040/welcome/trouble")
      |> html_response(200)

    # In the app the connection is said in words: the address and the key
    # are on the app's own connection screen, which the card opens.
    assert html =~ "Reached directly"
    assert html =~ ~s(id="trouble-server-connection")
    # What is so, in a sentence, and why.
    assert html =~ "reaches your Loopyard, but isn't signed in at this address"
    assert html =~ "arrived without its saved sign-in"
    # The ways back in, one thing to do each: a device that's signed in,
    # and the computer itself. No relay here, so no other way to offer.
    assert html =~ "Ways back in"
    assert html =~ ~s(id="trouble-back")
    assert html =~ "is asking to connect"
    assert html =~ "loopyard open"
    refute html =~ "loopyard://route?try="
    # What it saw, folded away: for working out why.
    assert html =~ ~s(<details id="trouble-details")
    assert html =~ "Allowed here before"
    assert html =~ "Missing"
    assert html =~ "This is where it stops"
    assert html =~ ~s(aria-current="step")
    refute html =~ Loopyard.Machines.local().name

    # A browser is told the same, without what only the app has.
    html = build_conn() |> get("/welcome/trouble") |> html_response(200)
    assert html =~ "Trouble connecting"
    refute html =~ ~s(id="trouble-app")
    refute html =~ "loopyard://route"
  end
end
