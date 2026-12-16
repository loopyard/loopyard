defmodule LoopyardWeb.StaySignedInTest do
  @moduledoc """
  The tripwire: a device that was signed in before a change is still signed
  in after it.

  `test/fixtures/signed_in` is a Loopyard's state as a real server wrote it
  (its key, its signing secret, a person and their phone), and beside it
  exactly what that phone was left holding (`held.json`: its session
  cookie, its pass, the name of its copy of the app, the server's key as
  the app filed it). Nothing here is made by today's code: it is read by
  it. So whatever a change does to how a session is signed, how a pass is
  worked out, what a cookie is called, how a device is written to disk or
  how the server's key is told, a test here fails if a device out in the
  world would be turned away by it.

  **A failure here means the change locks devices out.** It is not fixed
  by making the fixture again. It is taken to the owner first: he decides
  whether every device signing in again is worth it. Only once he has
  said yes is the fixture remade (`mix test --only remake_signed_in`),
  and the change says how each device gets back in.
  """
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Plug.Conn

  alias Loopyard.{Device, People, Person, ServerKey, Store}

  @endpoint LoopyardWeb.Endpoint
  @fixture Path.expand("../fixtures/signed_in", __DIR__)
  @app "Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X) AppleWebKit/605.1.15 LoopyardShell/133"

  @stop """


  ==================================================================
  STOP. THIS CHANGE LOCKS DEVICES OUT.

  A phone that was signed in before this change would be turned away
  after it. Do not remake the fixture to make this pass. Tell the owner
  what would break and how each device gets back in, and get a yes
  first (see the moduledoc of this test).
  ==================================================================
  """

  # The state the phone was signed in to, read as the server reads its own:
  # the home is the fixture's (a copy, so nothing is written into the
  # repository), and the port the one the names were made on.
  setup context do
    if context[:remake_signed_in], do: remaking(), else: signed_in()
  end

  defp remaking do
    was = {Application.fetch_env!(:loopyard, :home), Application.get_env(:loopyard, :port)}
    Application.put_env(:loopyard, :port, 4040)
    on_exit(fn -> put_back(was) end)
    :ok
  end

  defp put_back({home, port}) do
    Application.put_env(:loopyard, :home, home)

    if port,
      do: Application.put_env(:loopyard, :port, port),
      else: Application.delete_env(:loopyard, :port)
  end

  defp signed_in do
    held = @fixture |> Path.join("held.json") |> File.read!() |> Jason.decode!()

    home =
      Path.join(System.tmp_dir!(), "loopyard-signed-in-#{System.unique_integer([:positive])}")

    File.cp_r!(Path.join(@fixture, "home"), home)
    # A key file is kept to its owner alone, which a checkout does not keep.
    File.chmod!(Path.join(home, "tls"), 0o700)
    File.chmod!(Path.join([home, "tls", "key.pem"]), 0o600)

    was = {Application.fetch_env!(:loopyard, :home), Application.get_env(:loopyard, :port)}
    Application.put_env(:loopyard, :home, home)
    Application.put_env(:loopyard, :port, 4040)

    # Off the disk, by the server's own reading of its files.
    records = Store.on_disk(Person) ++ Store.on_disk(Device)
    Enum.each(records, &Store.put/1)

    on_exit(fn ->
      put_back(was)
      for %module{id: id} <- records, do: Store.delete(module, id)
      File.rm_rf!(home)
    end)

    %{held: held, home: home, records: records}
  end

  defp secret_key_base(home),
    do: home |> Path.join("secret_key_base") |> File.read!() |> String.trim()

  # A request as the phone's browser engine sends it: only its cookies.
  defp arriving(scheme, cookies, home) do
    %{build_conn(:get, "/") | scheme: scheme, secret_key_base: secret_key_base(home)}
    |> put_req_header("user-agent", @app)
    |> then(
      &Enum.reduce(cookies, &1, fn {name, value}, conn -> put_req_cookie(conn, name, value) end)
    )
    |> fetch_cookies()
  end

  test "its files are still read: the person and the phone are there", %{
    held: held,
    records: records
  } do
    assert Enum.any?(records, &match?(%Person{}, &1)), @stop

    device = People.device(held["device"])
    assert device, @stop
    assert device.install == held["install"], @stop
    assert device.person_id == held["person"], @stop
  end

  test "the cookies are still called what the phone holds them as" do
    assert LoopyardWeb.Session.name(:https) == "__Host-loopyard2", @stop
    assert LoopyardWeb.Session.name(:http) == "_loopyard2", @stop
  end

  test "the session it holds still says who it is", %{held: held, home: home} do
    for {scheme, kept} <- [https: held["session"]["https"], http: held["session"]["http"]] do
      conn =
        scheme
        |> arriving(%{kept["name"] => kept["value"]}, home)
        |> LoopyardWeb.Session.call([])
        |> fetch_session()

      found = People.authenticate(get_session(conn, "device"))
      assert found, @stop
      {person, device} = found
      assert person.id == held["person"], @stop
      assert device.id == held["device"], @stop
    end
  end

  test "the pass it holds is still its pass, at every address", %{held: held} do
    for kept <- [held["pass"]["https"], held["pass"]["http"]] do
      cookies = %{kept["name"] => kept["value"], "_loopyard_install" => held["install"]}
      device = LoopyardWeb.Pass.holder(cookies)
      assert device, @stop
      assert device.id == held["device"], @stop
    end
  end

  test "with the pass alone it is let in, as the same device", %{held: held} do
    # No session: an address it has not been to, or a session that ended.
    conn =
      build_conn()
      |> put_req_header("user-agent", @app)
      |> put_req_cookie(held["pass"]["http"]["name"], held["pass"]["http"]["value"])
      |> put_req_cookie("_loopyard_install", held["install"])
      |> get("/people/me")

    assert conn.status == 200, @stop

    found = People.authenticate(get_session(conn, "device"))
    assert found, @stop
    assert elem(found, 1).id == held["device"], @stop
    # Still one device, not a second one beside it.
    assert length(People.devices(held["person"])) == 1, @stop
  end

  test "the server is still the server the phone knows: the same key", %{held: held} do
    # The app files its pass and this server's addresses under this key, and
    # goes nowhere that does not present it.
    assert Base.url_encode64(ServerKey.pin(), padding: false) == held["key"], @stop
    [key, _pass] = String.split(held["pass"]["https"]["value"], ".", parts: 2)
    assert key == held["key"], @stop
  end

  test "a phone that is not the copy the pass was given to is still turned away", %{held: held} do
    # The other half of the promise: staying signed in never became letting
    # anything in.
    kept = held["pass"]["https"]
    other = "FFFFFFFF-0000-4000-8000-000000000000"
    refute LoopyardWeb.Pass.holder(%{kept["name"] => kept["value"], "_loopyard_install" => other})
    refute People.authenticate(String.duplicate("a", 43))
  end

  # Only once the owner has said yes to signing every device out
  # (`mix test --only remake_signed_in`): writes the fixture again, by the
  # code as it is now.
  @tag :remake_signed_in
  test "remake the fixture" do
    home = Path.join(@fixture, "home")
    File.rm_rf!(home)
    File.mkdir_p!(home)
    Application.put_env(:loopyard, :home, home)

    secret_key_base = 64 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)
    File.write!(Path.join(home, "secret_key_base"), secret_key_base)
    :ok = ServerKey.ensure!()

    {:ok, person} = People.create("Fixture #{System.unique_integer([:positive])}", "owner")
    {device, secret} = People.add_device(person, @app, {10, 0, 1, 35})
    install = "5C2D7E0A-91B4-4F3E-A6C8-0D1E2F3A4B5C"
    :ok = People.installed(device, install)
    device = People.device(device.id)

    session =
      for scheme <- [:https, :http], into: %{} do
        conn =
          %{build_conn(:get, "/") | scheme: scheme, secret_key_base: secret_key_base}
          |> LoopyardWeb.Session.call([])
          |> fetch_session()
          |> put_session("device", secret)
          |> send_resp(200, "")

        name = LoopyardWeb.Session.name(scheme)
        {scheme, %{name: name, value: conn.resp_cookies[name].value}}
      end

    key = Base.url_encode64(ServerKey.pin(), padding: false)
    value = key <> "." <> People.pass_for(device)

    held = %{
      person: person.id,
      device: device.id,
      install: install,
      key: key,
      session: session,
      pass: %{
        https: %{name: "__Host-loopyard_pass", value: value},
        http: %{name: "_loopyard_pass", value: value}
      }
    }

    File.write!(Path.join(@fixture, "held.json"), Jason.encode!(held, pretty: true))
    person_file = File.read!(Store.file(Person, person.id))
    device_file = File.read!(Store.file(Device, device.id))
    # Only what a device's staying signed in rests on is kept.
    for name <- File.ls!(home),
        name not in ~w(tls secret_key_base people devices),
        do: File.rm_rf!(Path.join(home, name))

    for name <- File.ls!(Path.join(home, "tls")),
        name not in ~w(key.pem cert.pem cert.json),
        do: File.rm_rf!(Path.join([home, "tls", name]))

    Store.delete(Device, device.id)
    Store.delete(Person, person.id)
    # Deleting took their files too: put back as they were written.
    File.mkdir_p!(Path.join(home, "people"))
    File.mkdir_p!(Path.join(home, "devices"))
    File.write!(Path.join([home, "people", person.id <> ".json"]), person_file)
    File.write!(Path.join([home, "devices", device.id <> ".json"]), device_file)
  end
end
