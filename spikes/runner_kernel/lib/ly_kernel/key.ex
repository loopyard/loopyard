defmodule LyKernel.Key do
  @moduledoc """
  The machine's key (as `LoopyardRunner.MachineKey`) and the server's pin
  (as `Loopyard.Pin`), owned by the kernel so a bundle never has to carry
  or rewrite them. Made once, owner-only.
  """

  @doc "This machine's identity: `%{certificate:, key:}`, made the first time."
  def identity do
    file = Path.join(LyKernel.home(), "machine.pem")

    with {:ok, pem} <- File.read(file),
         {:ok, %{certificate: c, key: k}} <- Tether.Authority.from_pem(pem) do
      %{certificate: c, key: k}
    else
      _ ->
        root = Tether.Authority.new("loopyard machine")
        id = Tether.Authority.issue(root, "loopyard machine", :client, days: :never)
        File.mkdir_p!(Path.dirname(file))
        File.write!(file <> ".part", "")
        File.chmod!(file <> ".part", 0o600)
        File.write!(file <> ".part", Tether.Authority.to_pem(id))
        File.rename!(file <> ".part", file)
        %{certificate: id.certificate, key: id.key}
    end
  end

  @doc "What `:ssl` shows the server."
  def certs_keys, do: [%{cert: identity().certificate, key: {:ECPrivateKey, identity().key}}]

  @doc "The TLS options that hold whatever answers to the server's pin, before anything is sent."
  def held_to(pin \\ LyKernel.pin()),
    do: [verify: :verify_peer, cacerts: [], verify_fun: {&__MODULE__.pinned/3, pin}]

  @doc false
  def pinned(_cert, {:extension, _}, pin), do: {:unknown, pin}

  def pinned(cert, _event, pin) do
    der = :public_key.pkix_encode(:OTPCertificate, cert, :otp)
    if matches?(der, pin), do: {:valid, pin}, else: {:fail, :not_the_server}
  end

  @doc "The pin of a DER certificate: SHA-256 of its SubjectPublicKeyInfo."
  def of_cert(der) do
    {:Certificate, tbs, _, _} = :public_key.pkix_decode_cert(der, :plain)
    spki = :public_key.der_encode(:SubjectPublicKeyInfo, elem(tbs, 7))
    "sha256//" <> Base.encode64(:crypto.hash(:sha256, spki))
  end

  def matches?(der, pin) do
    mine = of_cert(der)
    byte_size(mine) == byte_size(pin) and :crypto.hash_equals(mine, pin)
  rescue
    _ -> false
  end
end
