defmodule LoopyardWeb.RemoteGateTest do
  # Remote access is each person's own: through the relay, a person whose
  # remote access is not paid for reaches only the page that sells it, and
  # the ways in and out. On this computer or its network nothing is gated.
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Loopyard.{Settings, TestSession}
  alias Loopyard.Ports.Door
  alias Loopyard.Remote.Paid
  alias LoopyardWeb.{Relayed, RemoteGate}

  @endpoint LoopyardWeb.Endpoint
  @app "Mozilla/5.0 (iPhone) LoopyardShell/70"
  @sell "/remote/subscription"
  @day 86_400_000

  setup do
    on_exit(fn ->
      Settings.put("remote_place", nil)
      Settings.put("remote_paid", nil)
    end)

    # The shop's last answer: no place for everyone.
    Settings.put("remote_place", false)
    :ok
  end

  defp person(role) do
    {person, device, secret} =
      TestSession.device("Gate #{System.unique_integer([:positive])}", role)

    conn =
      build_conn()
      |> Plug.Test.init_test_session(%{"device" => secret})
      |> Plug.Conn.put_req_header("user-agent", @app)

    %{person: person, device: device, direct: conn, away: Relayed.mark(conn)}
  end

  defp now, do: System.os_time(:millisecond)

  test "an uncovered person through the relay is sent to the page that sells it, from anywhere" do
    # The owner is not special.
    %{away: away, device: device} = person("owner")

    # A controller page, and a LiveView's first render.
    assert get(away, "/app/here") |> redirected_to() == @sell
    assert get(away, "/settings") |> redirected_to() == @sell
    assert {:error, {:redirect, %{to: @sell}}} = live(away, "/agents")

    # The page itself, and from it a live navigation elsewhere.
    {:ok, view, html} = live(away, @sell)
    assert html =~ "You are away from"
    assert has_element?(view, "#subscribe-away")
    assert {:error, {:redirect, %{to: @sell}}} = live_redirect(view, to: "/settings")

    # A forwarded port, through the relay, by the same decision.
    refute Door.admit?({:device, device}, %{relayed: true})
    assert Door.admit?({:device, device}, %{relayed: false})
  end

  test "an uncovered person through the relay can still sign in, allow a device and sign out" do
    %{away: away} = person("member")
    assert {:ok, _view, _html} = live(away, "/devices/new")
    assert get(away, "/hello") |> html_response(200)
    assert get(build_conn() |> Relayed.mark(), "/welcome") |> html_response(200)
    conn = post(away, "/signout")
    assert redirected_to(conn) =~ "/welcome"
  end

  test "on this computer or its network nothing is gated" do
    %{direct: direct, device: device} = person("member")
    assert get(direct, "/settings") |> html_response(200)
    assert {:ok, _view, _html} = live(direct, "/agents")
    {:ok, view, _html} = live(direct, @sell)
    refute has_element?(view, "#subscribe-away")
    assert Door.admit?({:device, device}, %{relayed: false})
  end

  test "a covered person through the relay gets in, with three days' grace past the end" do
    %{away: away, person: person, device: device} = person("member")

    Paid.put(person.id, "ai.loopyard.app.remote.monthly", now() + @day)
    assert get(away, "/settings") |> html_response(200)
    assert {:ok, _view, _html} = live(away, "/agents")
    assert Door.admit?({:device, device}, %{relayed: true})

    # Ended two days ago: a renewal not heard of yet.
    Paid.put(person.id, "ai.loopyard.app.remote.monthly", now() - 2 * @day)
    assert RemoteGate.covered?(person)
    assert get(away, "/settings") |> html_response(200)

    # Ended four days ago: no longer.
    Paid.put(person.id, "ai.loopyard.app.remote.monthly", now() - 4 * @day)
    refute RemoteGate.covered?(person)
    assert get(away, "/settings") |> redirected_to() == @sell
  end

  test "a place for everyone covers everyone" do
    Settings.put("remote_place", %{"product" => nil, "until" => now() + @day, "for" => "everyone"})

    %{away: away, person: person} = person("member")
    assert RemoteGate.covered?(person)
    assert get(away, "/settings") |> html_response(200)

    # Run out: no longer.
    Settings.put("remote_place", %{"product" => nil, "until" => now() - 1, "for" => "everyone"})
    refute RemoteGate.covered?(person)
  end

  test "never heard from the shop: not gated" do
    Settings.put("remote_place", nil)
    %{away: away, person: person} = person("member")
    assert RemoteGate.covered?(person)
    assert get(away, "/settings") |> html_response(200)
  end
end
