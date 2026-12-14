defmodule LoopyardWeb.PassTest do
  @moduledoc "The app's pass: signed in by itself at any address, a new session each time."
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Plug.Conn

  alias Loopyard.People

  @endpoint LoopyardWeb.Endpoint
  @app "Mozilla/5.0 (iPhone) LoopyardShell/100"
  @install "0E1B6E0C-6C1B-4B7E-9E63-2F1E7B5A9C11"

  defp app(conn), do: put_req_header(conn, "user-agent", @app)

  defp pass(conn) do
    {name, %{value: value}} =
      Enum.find(conn.resp_cookies, fn {name, _} -> name =~ "loopyard_pass" end)

    {name, value}
  end

  test "a signed-in app is given a pass, and with it alone is signed in elsewhere as the same device" do
    name = "Passer #{System.unique_integer([:positive])}"

    home =
      build_conn()
      |> Loopyard.TestSession.conn(name)
      |> app()
      |> put_req_cookie("_loopyard_install", @install)

    home = get(home, "/people/me")
    assert home.status == 200
    {cookie, value} = pass(home)
    # The value says whose key it is for, so the app files it by the server's key.
    [key, _token] = String.split(value, ".", parts: 2)
    assert Base.url_decode64!(key, padding: false) == Loopyard.ServerKey.pin()
    assert home.resp_cookies[cookie].http_only
    # And where else this Loopyard is reached, for the app to choose between.
    assert {_, %{value: places}} =
             Enum.find(home.resp_cookies, fn {name, _} -> name =~ "loopyard_at" end)

    assert places =~ ~r/\Ak=[\w-]+\|n=[^|]+(\|[dr]=https:\/\/[^|]+)*\z/

    person = Enum.find(People.list(), &(&1.name == name))
    assert [%{install: @install} = device] = People.devices(person.id)

    # Another address: no session, only the pass. In, with a session of its own.
    away =
      build_conn()
      |> app()
      |> put_req_cookie(cookie, value)
      |> put_req_cookie("_loopyard_install", @install)
      |> get("/people/me")

    assert away.status == 200
    secret = get_session(away, "device")
    assert {%{id: id}, %{id: device_id}} = People.authenticate(secret)
    assert id == person.id
    # The same copy of the app is the same device, not a second one.
    assert device_id == device.id
    assert length(People.devices(person.id)) == 1

    # A copy of the app on another device that came by the pass (a keychain
    # that syncs, a backup) is not let in by it: a pass is for the copy it
    # was given to, and never makes a device. It asks like anything else.
    other =
      build_conn()
      |> app()
      |> put_req_cookie(cookie, value)
      |> put_req_cookie("_loopyard_install", "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")
      |> get("/people/me")

    assert redirected_to(other) =~ "/welcome"
    # Its pass is left with it: only signing out takes a pass.
    refute other.resp_cookies[cookie]
    assert length(People.devices(person.id)) == 1

    # Nor a pass from before passes said whose copy they were for.
    old = 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)

    Loopyard.Store.put(%Loopyard.Pass{
      id: Loopyard.new_id(),
      person_id: person.id,
      token_hash: :crypto.hash(:sha256, old) |> Base.encode16(case: :lower),
      created_at: Loopyard.now(),
      install: nil
    })

    legacy =
      build_conn()
      |> app()
      |> put_req_cookie(cookie, key <> "." <> old)
      |> put_req_cookie("_loopyard_install", @install)
      |> get("/people/me")

    assert redirected_to(legacy) =~ "/welcome"

    # A browser with the same cookie is not signed in by it.
    browser =
      build_conn()
      |> put_req_cookie(cookie, value)
      |> put_req_cookie("_loopyard_install", @install)
      |> get("/people/me")

    assert redirected_to(browser) =~ "/welcome"

    # Removing the app's device leaves it a pass that opens nothing: it
    # does not sign itself in again, and asks like a new device.
    People.remove_device(device.id)

    gone =
      build_conn()
      |> app()
      |> put_req_cookie(cookie, value)
      |> put_req_cookie("_loopyard_install", @install)
      |> get("/people/me")

    assert redirected_to(gone) =~ "/welcome"
    refute get_session(gone, "device")
  end

  test "a copy's pass is the same every time it is given; removing another device leaves it, removing the app's makes it open nothing" do
    name = "Keeper #{System.unique_integer([:positive])}"
    signed = build_conn() |> Loopyard.TestSession.conn(name)
    person = Enum.find(People.list(), &(&1.name == name))

    # A session that says it is the app but not which copy gets no pass.
    nameless = signed |> app() |> get("/people/me")
    refute Enum.any?(nameless.resp_cookies, fn {name, _} -> name =~ "loopyard_pass" end)

    ask = fn ->
      signed |> app() |> put_req_cookie("_loopyard_install", @install) |> get("/people/me")
    end

    # Asked again and again, at once or apart, it is one pass: nothing is
    # kept of it here, and there is no older one to be left holding.
    stored = fn -> Enum.count(Loopyard.Store.all(Loopyard.Pass), &(&1.person_id == person.id)) end

    passes =
      1..10 |> Task.async_stream(fn _ -> pass(ask.()) end) |> Enum.map(fn {:ok, p} -> p end)

    assert [{cookie, value}] = Enum.uniq(passes)
    assert stored.() == 0

    # Shown back, it is not given again.
    shown = signed |> app() |> put_req_cookie("_loopyard_install", @install)
    shown = shown |> put_req_cookie(cookie, value) |> get("/people/me")
    refute Map.has_key?(shown.resp_cookies, cookie)

    # Another device of theirs is removed (a browser, say): the app, which
    # may be away with nobody to let it back in, keeps its pass.
    {_device, _secret} = People.add_device(person, "Mozilla/5.0 Safari/605", {127, 0, 0, 1})
    other = Enum.find(People.devices(person.id), &(&1.install == nil))
    People.remove_device(other.id)

    there = fn ->
      build_conn()
      |> app()
      |> put_req_cookie(cookie, value)
      |> put_req_cookie("_loopyard_install", @install)
      |> get("/people/me")
    end

    assert there.().status == 200

    # The app's own device is removed: its pass opens nothing any more.
    mine = Enum.find(People.devices(person.id), &(&1.install == @install))
    People.remove_device(mine.id)
    assert redirected_to(there.()) =~ "/welcome"
  end

  # What locked every app out on 2026-12-13: after restarts, the app's
  # requests in flight together were each given a new pass, each taking
  # the last one back; the app kept one the server no longer had, and at
  # its next address that pass opened nothing and was taken from it.
  test "an app that kept an older of the passes given together still gets in, at every address" do
    install = "C0FFEE00-" <> Integer.to_string(System.unique_integer([:positive])) <> "-4B7E-9E63"
    name = "Racer #{System.unique_integer([:positive])}"
    signed = build_conn() |> Loopyard.TestSession.conn(name)
    ask = fn -> signed |> app() |> put_req_cookie("_loopyard_install", install) end

    # Two requests given passes one after the other: the same pass, so
    # whichever the app keeps is good.
    {cookie, kept} = ask.() |> get("/people/me") |> pass()
    {_cookie, newer} = ask.() |> get("/people/me") |> pass()
    assert kept == newer

    # At another address (the relay, or home again after a restart) it
    # has no session there, only the pass it kept.
    there = fn ->
      build_conn()
      |> app()
      |> put_req_cookie(cookie, kept)
      |> put_req_cookie("_loopyard_install", install)
      |> get("/people/me")
    end

    first = there.()
    assert first.status == 200, "the kept pass did not sign the app in"

    # A second address, and the first still works: signing in at one does
    # not sign it out at another.
    second = there.()
    assert second.status == 200

    again =
      build_conn()
      |> app()
      |> Plug.Test.recycle_cookies(first)
      |> put_req_cookie("_loopyard_install", install)
      |> get("/people/me")

    assert again.status == 200, "signing in at the second address signed out the first"
  end

  test "a pass that opens nothing for an app still allowed here is not taken from it" do
    install = "C0FFEE00-" <> Integer.to_string(System.unique_integer([:positive])) <> "-4B7E-9E63"
    name = "Unlucky #{System.unique_integer([:positive])}"
    signed = build_conn() |> Loopyard.TestSession.conn(name)

    {cookie, _value} =
      signed
      |> app()
      |> put_req_cookie("_loopyard_install", install)
      |> get("/people/me")
      |> pass()

    conn =
      build_conn()
      |> app()
      |> put_req_cookie(cookie, "a2V5.not-a-pass-this-server-gave-anyone-at-all")
      |> put_req_cookie("_loopyard_install", install)
      |> get("/people/me")

    assert redirected_to(conn) =~ "/welcome"
    refute Map.has_key?(conn.resp_cookies, cookie), "the app's pass was taken back"
  end

  test "a browser is never given a pass" do
    conn =
      build_conn()
      |> Loopyard.TestSession.conn("Browser #{System.unique_integer([:positive])}")
      |> get("/people/me")

    assert conn.status == 200
    refute Enum.any?(conn.resp_cookies, fn {name, _} -> name =~ "loopyard_pass" end)
  end

  # Passes were first worked out from the signing secret; they are now
  # worked out from the server's key. An app holding one of the first
  # kind still gets in, and is handed the new kind as it does.
  test "a pass of the first kind still signs the app in, and it is given the new one" do
    install = "0E1B6E0C-#{System.unique_integer([:positive])}-4B7E-9E63-2F1E7B5A9C11"
    name = "Older #{System.unique_integer([:positive])}"

    build_conn()
    |> Loopyard.TestSession.conn(name)
    |> app()
    |> put_req_cookie("_loopyard_install", install)
    |> get("/people/me")

    device = Enum.find(Loopyard.Store.all(Loopyard.Device), &(&1.install == install))

    old_key =
      Plug.Crypto.KeyGenerator.generate(
        LoopyardWeb.Endpoint.config(:secret_key_base),
        "loopyard app pass",
        length: 32
      )

    old =
      :hmac
      |> :crypto.mac(:sha256, old_key, "loopyard pass|" <> device.id <> "|" <> install)
      |> Base.url_encode64(padding: false)

    assert {:ok, _secret} = People.enter(old, install)

    if Loopyard.ServerKey.secret("app pass"),
      do: refute(old == People.pass_for(device))
  end
end
