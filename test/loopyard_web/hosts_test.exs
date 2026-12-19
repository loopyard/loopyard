defmodule LoopyardWeb.HostsTest do
  use ExUnit.Case, async: true

  import Phoenix.ConnTest

  alias LoopyardWeb.Hosts

  @endpoint LoopyardWeb.Endpoint

  test "plain http answers only to names that can only mean this machine" do
    assert Hosts.allowed?("localhost")
    assert Hosts.allowed?("LOCALHOST.")
    assert Hosts.allowed?("127.0.0.1")
    assert Hosts.allowed?("[::1]")
    assert Hosts.allowed?("10.0.1.77")
    {:ok, name} = :inet.gethostname()
    assert Hosts.allowed?(to_string(name))

    refute Hosts.allowed?("evil.example")
    refute Hosts.allowed?("localhost.evil.example")
    refute Hosts.allowed?("127.0.0.1.evil.example")
    refute Hosts.allowed?("")
  end

  test "every answer says it is a Loopyard's, which is how the app tells one from another site" do
    for path <- ["/", "/welcome", "/no-such-page"] do
      conn =
        build_conn()
        |> Plug.Conn.put_req_header("user-agent", "t")
        |> Map.put(:method, "HEAD")
        |> dispatch(@endpoint, :head, path)

      assert Plug.Conn.get_resp_header(conn, "x-loopyard") == ["2"], path
    end
  end

  test "a page that gave its own name this machine's address is given nothing" do
    for path <- ["/", "/inference", "/machines/join/x", "/assets/app.js", "/hello"] do
      conn = build_conn() |> Map.put(:host, "rebound.evil.example") |> get(path)
      assert conn.status == 403, path
      assert conn.resp_body =~ "http://localhost"
    end

    conn = build_conn() |> Map.put(:host, "rebound.evil.example") |> post("/hello", %{})
    assert conn.status == 403
  end

  test "under its own names it answers as before" do
    code = Loopyard.Machines.invite()

    for host <- ["localhost", "127.0.0.1"] do
      conn = build_conn() |> Map.put(:host, host) |> get("/machines/join/#{code}")
      assert conn.status == 200, host
    end
  end

  test "over TLS the name is not looked at: the certificate is what a browser checks there" do
    code = Loopyard.Machines.invite()
    conn = get(build_conn(), "https://studio.tail1234.ts.net/machines/join/#{code}")
    assert conn.scheme == :https

    assert conn.status == 200
  end

  test "behind an https proxy (--url), what it passes on over plain http is https" do
    Application.put_env(:loopyard, :https_hosts, ["demo.example"])
    on_exit(fn -> Application.delete_env(:loopyard, :https_hosts) end)

    proxied = Hosts.proxied(%{build_conn() | host: "demo.example"}, [])
    assert proxied.scheme == :https and proxied.port == 443

    # Any other name is what it was, and so is https already.
    assert Hosts.proxied(%{build_conn() | host: "localhost"}, []).scheme == :http
    https = %{build_conn() | scheme: :https, host: "other.example"}
    assert Hosts.proxied(https, []) == https
  end
end
