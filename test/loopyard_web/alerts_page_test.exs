defmodule LoopyardWeb.AlertsPageTest do
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Loopyard.{People, ServerKey, TestSession}
  alias Loopyard.Alerts.{Policy, Rules}

  @endpoint LoopyardWeb.Endpoint
  @address %{
    "token" => String.duplicate("cd", 32),
    "key" => Base.encode64(<<1::256>>),
    "env" => "sandbox"
  }

  setup do
    {person, device, secret} = TestSession.device("Alerted #{System.unique_integer([:positive])}")
    on_exit(fn -> People.remove(person.id) end)

    {:ok,
     person: person,
     device: device,
     conn: Plug.Test.init_test_session(build_conn(), %{"device" => secret})}
  end

  test "each kind is turned off and on by itself, for the person", ctx do
    {:ok, page, html} = live(ctx.conn, "/alerts")
    for rule <- Loopyard.Alerts.rules(), do: assert(html =~ Plug.HTML.html_escape(rule.label()))

    kinds = Enum.map(Loopyard.Alerts.rules(), & &1.kind())
    render_change(page, "choose", %{"kinds" => kinds -- ["finished"]})
    refute Policy.on?(Rules.Finished, People.get(ctx.person.id))
    assert Policy.on?(Rules.NeedsAnswer, People.get(ctx.person.id))
    # Only what was chosen is kept: the rest go on following their rule.
    assert People.get(ctx.person.id).alerts == %{"finished" => false}
    refute has_element?(page, "#alert-finished[checked]")

    render_change(page, "choose", %{"kinds" => kinds})
    assert Policy.on?(Rules.Finished, People.get(ctx.person.id))
  end

  test "a browser says where alerts go; the app turns them on, or says what is in the way", ctx do
    {:ok, page, _} = live(ctx.conn, "/alerts")
    render_hook(page, "standing", %{"status" => "none"})
    assert has_element?(page, "#alerts-browser")
    refute has_element?(page, "button", "Turn on")

    render_hook(page, "standing", %{"status" => "off"})
    page |> element("button", "Turn on") |> render_click()
    assert_push_event(page, "alerts-on", %{})

    render_hook(page, "standing", %{"status" => "refused"})
    page |> element("button", "Open Settings") |> render_click()
    assert_push_event(page, "alerts-settings", %{})

    render_hook(page, "standing", %{"status" => "on"})
    assert has_element?(page, "button", "Send a test")
    assert page |> element("button", "Send a test") |> render_click() =~ "not on for this device"
  end

  test "the app says where this device's alerts go, and hears what still stands", ctx do
    assert %{"wanted" => false, "keep" => [], "server" => pin} =
             ctx.conn |> post("/alerts/device", %{}) |> json_response(200)

    assert pin == ServerKey.pin()

    assert %{"wanted" => true} =
             ctx.conn |> post("/alerts/device", %{"address" => @address}) |> json_response(200)

    assert People.device(ctx.device.id).push == @address

    # Opened at another address of this server: it is still wanted.
    assert %{"wanted" => true} = ctx.conn |> post("/alerts/device", %{}) |> json_response(200)

    assert ctx.conn
           |> post("/alerts/device", %{"address" => %{"token" => "x"}})
           |> json_response(422)

    assert %{"wanted" => false} =
             ctx.conn |> post("/alerts/device", %{"off" => true}) |> json_response(200)

    assert People.device(ctx.device.id).push == nil
  end

  test "nobody signed out says where alerts go" do
    conn = build_conn() |> Plug.Test.init_test_session(%{}) |> post("/alerts/device", %{})
    assert conn.status in [302, 401, 403]
  end
end
