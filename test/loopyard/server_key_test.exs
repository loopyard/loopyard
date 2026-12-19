defmodule Loopyard.ServerKeyTest do
  # A second, TLS listener for the same endpoint, dialled by a second runner
  # link: the real code at both ends, with only the address changed.
  use Loopyard.Case, async: false

  alias Loopyard.{Pin, ServerKey}

  @tls_port 4944

  setup do
    :ok = ServerKey.ensure!()

    start_supervised!(
      {Bandit,
       plug: LoopyardWeb.Endpoint,
       scheme: :https,
       ip: {127, 0, 0, 1},
       port: @tls_port,
       certfile: ServerKey.certfile(),
       keyfile: ServerKey.keyfile(),
       startup_log: false}
    )

    :ok
  end

  defp tls_link(pin) do
    {:ok, {machine, token}} = Machines.create("tls-#{System.unique_integer([:positive])}")
    on_exit(fn -> Machines.remove(machine.id) end)

    start_supervised!(
      {LoopyardRunner.Link,
       name: :tls_link,
       url: "https://127.0.0.1:#{@tls_port}",
       pin: pin,
       token: token,
       machine: machine.name},
      id: :tls_link
    )

    machine
  end

  test "the key is made once and its pin does not change" do
    pin = ServerKey.pin()
    assert {:ok, ^pin} = Pin.parse(pin)
    :ok = ServerKey.ensure!()
    assert ServerKey.pin() == pin

    # Only the key is kept from before: the certificate is made again, for
    # the same key, so the pin stays.
    File.rm!(ServerKey.certfile())
    assert ServerKey.pin() == pin
    assert File.stat!(ServerKey.keyfile()).mode |> Bitwise.band(0o077) == 0
  end

  test "a pin is written as curl writes it, and anything else is refused" do
    assert :error = Pin.parse("sha256//short")
    assert :error = Pin.parse("md5//" <> Base.encode64(:crypto.strong_rand_bytes(32)))
    assert :error = Pin.parse(nil)
    good = "sha256//" <> Base.encode64(:crypto.strong_rand_bytes(32))
    assert {:ok, ^good} = Pin.parse("  " <> good <> "\n")
  end

  test "a runner holding the server's key attaches over TLS" do
    machine = tls_link(ServerKey.pin())
    eventually(fn -> Machines.attached?(machine.id) end, "the runner attaching over TLS")
  end

  test "a runner holding another key does not attach" do
    machine = tls_link("sha256//" <> Base.encode64(:crypto.strong_rand_bytes(32)))
    Process.sleep(1_500)
    refute Machines.attached?(machine.id)
    refute LoopyardRunner.Link.up?(:tls_link)
  end

  @tag :curl
  test "the join line's curl accepts this server's key and refuses any other" do
    if System.find_executable("curl") == nil, do: flunk("curl is needed for this test")

    endpoint = Application.get_env(:loopyard, LoopyardWeb.Endpoint)
    Application.put_env(:loopyard, LoopyardWeb.Endpoint, Keyword.put(endpoint, :https, []))
    on_exit(fn -> Application.put_env(:loopyard, LoopyardWeb.Endpoint, endpoint) end)

    pin = ServerKey.pin()
    url = "https://127.0.0.1:#{@tls_port}/machines/join/#{Machines.invite()}"

    {script, 0} =
      System.cmd("curl", ["-fsS", "--pinnedpubkey", pin, "-k", url], stderr_to_stdout: true)

    # The script carries the key on: to the program's download and the runner.
    assert script =~ "key='#{pin}'"
    assert script =~ ~s(curl -fsSLk --pinnedpubkey "$key" "$url/download/)
    assert script =~ ~s(runner install --url "$url" --key "$key" --link "$link")

    other = "sha256//" <> Base.encode64(:crypto.strong_rand_bytes(32))

    {_, status} =
      System.cmd("curl", ["-fsS", "--pinnedpubkey", other, "-k", url], stderr_to_stdout: true)

    assert status != 0
  end

  test "the certificate is one a browser accepts, and making it again keeps the key" do
    cert = ServerKey.certfile() |> File.read!() |> :public_key.pem_decode() |> hd() |> elem(1)
    {:OTPCertificate, tbs, _, _} = :public_key.pkix_decode_cert(cert, :otp)

    extensions =
      for {:Extension, id, _critical, value} <- elem(tbs, 10), into: %{}, do: {id, value}

    # The names and addresses it is for, and that it is for a server.
    names = extensions[{2, 5, 29, 17}]
    assert {:dNSName, ~c"localhost"} in names
    assert {:iPAddress, <<127, 0, 0, 1>>} in names
    assert extensions[{2, 5, 29, 37}] == [{1, 3, 6, 1, 5, 5, 7, 3, 1}]

    # Good for a little over a year, which is as long as Apple allows.
    {:Validity, {_, from}, {_, to}} = elem(tbs, 5)

    days = fn text ->
      <<year::binary-4, month::binary-2, day::binary-2, _::binary>> = to_string(text)
      Date.from_iso8601!("#{year}-#{month}-#{day}")
    end

    assert Date.diff(days.(to), days.(from)) in 390..400

    # Left alone while it is current; made again for the same key when gone.
    pin = ServerKey.pin()
    :ok = ServerKey.ensure!()
    assert File.read!(ServerKey.certfile()) |> :public_key.pem_decode() |> hd() |> elem(1) == cert

    File.rm!(ServerKey.certfile())
    :ok = ServerKey.ensure!()
    assert ServerKey.pin() == pin
  end

  test "the network listener speaks HTTP/1.1 only, which a phone's Safari needs" do
    listeners = Loopyard.Application.listeners({0, 0, 0, 0}, 4999)
    assert listeners[:https][:http_2_options] == [enabled: false]
  end
end
