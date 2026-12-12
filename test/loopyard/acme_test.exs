defmodule Loopyard.AcmeTest do
  use ExUnit.Case, async: false

  alias Loopyard.ServerKey

  @moduletag :tmp_dir

  test "the request is for this server's own key and the names asked, and openssl takes it",
       %{tmp_dir: dir} do
    :ok = ServerKey.ensure!()
    file = Path.join(dir, "request.der")
    File.write!(file, ServerKey.request(["studio.loopyard.link", "studio.loopyard.dev"]))

    {text, 0} =
      System.cmd("openssl", ~w(req -inform der -in #{file} -noout -text -verify),
        stderr_to_stdout: true
      )

    assert text =~ ~r/verify OK|Certificate request self-signature verify OK/i
    assert text =~ "DNS:studio.loopyard.link"
    assert text =~ "DNS:studio.loopyard.dev"

    # The key in it is the one the pin is of.
    {pem, 0} = System.cmd("openssl", ~w(req -inform der -in #{file} -noout -pubkey))
    [{:SubjectPublicKeyInfo, spki, _}] = :public_key.pem_decode(pem)
    assert "sha256//" <> Base.encode64(:crypto.hash(:sha256, spki)) == ServerKey.pin()
  end

  test "the proof names the server and carries the authority's challenge, marked critical",
       %{tmp_dir: dir} do
    :ok = ServerKey.ensure!()
    digest = :crypto.hash(:sha256, "token.thumbprint")
    file = Path.join(dir, "proof.der")
    File.write!(file, ServerKey.proof_cert("studio.loopyard.link", digest))

    {text, 0} = System.cmd("openssl", ~w(x509 -inform der -in #{file} -noout -text))
    assert text =~ "DNS:studio.loopyard.link"
    assert text =~ ~r/1\.3\.6\.1\.5\.5\.7\.1\.31: critical/
    assert Loopyard.Pin.of_cert(File.read!(file)) == ServerKey.pin()
    assert :binary.match(File.read!(file), digest) != :nomatch
  end
end
