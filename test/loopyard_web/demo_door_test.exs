defmodule LoopyardWeb.DemoDoorTest do
  # The public demo's open door (`Loopyard.Demo`): one environment variable,
  # read by every request, so nothing here runs beside another test.
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Plug.Conn, only: [get_session: 2]

  alias Loopyard.People

  @endpoint LoopyardWeb.Endpoint
  @var "LOOPYARD_DEMO_LETS_ANYONE_IN"

  setup do
    was = System.get_env(@var)
    on_exit(fn -> if was, do: System.put_env(@var, was), else: System.delete_env(@var) end)
    System.delete_env(@var)
    :ok
  end

  test "shut unless the variable holds exactly its sentence" do
    for value <- [nil, "", "1", "true", "yes", "every-visitor-is-an-owner "] do
      if value, do: System.put_env(@var, value), else: System.delete_env(@var)
      refute Loopyard.Demo.open?()
      conn = get(build_conn(), "/remote")
      assert redirected_to(conn) == "/welcome"
      refute get_session(conn, "device")
    end
  end

  test "open, a stranger is let in as an owner of their own and reaches Remote access" do
    System.put_env(@var, "every-visitor-is-an-owner")
    before = length(People.list())

    conn = get(build_conn(), "/remote")
    assert redirected_to(conn) == "/remote"
    secret = get_session(conn, "device")
    assert {person, _device} = People.authenticate(secret)
    assert People.owner?(person)
    assert person.name =~ ~r/^Visitor \d+$/
    assert length(People.list()) == before + 1

    conn = conn |> recycle() |> get("/remote")
    assert html_response(conn, 200) =~ "Remote access"
    {:ok, _view, html} = live(conn)
    refute html =~ "remote-owner-only"

    # Another stranger is another person.
    other = get(build_conn(), "/") |> get_session("device")
    assert {other_person, _} = People.authenticate(other)
    assert other_person.id != person.id
  end

  test "open, the sign-in page sends a stranger on to the door" do
    System.put_env(@var, "every-visitor-is-an-owner")
    assert {:error, {:redirect, %{to: "/"}}} = live(build_conn(), "/welcome")
  end
end
