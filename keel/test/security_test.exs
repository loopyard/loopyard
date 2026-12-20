defmodule Keel.SecurityTest do
  # What a key in a host's options must never do: show up in a log line or
  # a crash report when a dial goes wrong (it did, twice, in the spike and
  # on the kernel's first real start).
  use Keel.Case, async: false

  import ExUnit.CaptureLog

  test "a dial that cannot start says its kind, never the options it was given", ctx do
    id = Tether.Authority.issue(Tether.Authority.new("k"), "k", :client, days: :never)
    secret = Base.encode16(id.key)

    log =
      capture_log(fn ->
        start_supervised!(
          {Keel.Node,
           store: ctx.store,
           protocol: "keel.test",
           carried: carried(),
           ways: fn _ ->
             [
               main: [
                 transport: :tls,
                 host: "127.0.0.1",
                 port: 1,
                 socket: [
                   certs_keys: [%{cert: id.certificate, key: {:ECPrivateKey, id.key}}],
                   not_an_option: :x
                 ]
               ]
             ]
           end}
        )

        eventually(fn -> Keel.Node.info().up == false end)
        Process.sleep(300)
        stop_supervised!(Keel.Node)
      end)

    refute log =~ secret
    refute log =~ Base.encode64(id.key)
    refute log =~ "ECPrivateKey"
    refute log =~ binary_part(inspect(id.key, limit: :infinity), 2, 40)
  end
end
