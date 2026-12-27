defmodule Loopyard.Pin do
  @moduledoc """
  A server is known by its key, not by its address or by who signed its
  certificate. Its pin is the SHA-256 of its public key (the certificate's
  SubjectPublicKeyInfo), written as curl's `--pinnedpubkey` writes it:
  `sha256//<base64>`. The same text works in the join command, in
  `loopyard runner start --key`, and in what the runner keeps.

  The address can be anything that reaches the server (a LAN address,
  Tailscale, a VPN, the relay): only the key is checked. That is what lets
  one server have a self-signed certificate and still be trusted, as SSH
  trusts a host key it has seen before.
  """

  require Record

  @hrl "public_key/include/OTP-PUB-KEY.hrl"
  Record.defrecordp(:certificate, :Certificate, Record.extract(:Certificate, from_lib: @hrl))

  Record.defrecordp(
    :tbs,
    :TBSCertificate,
    Record.extract(:TBSCertificate, from_lib: @hrl)
  )

  @prefix "sha256//"

  @doc "The pin of a DER-encoded certificate."
  def of_cert(der) when is_binary(der) do
    certificate(tbsCertificate: tbs) = :public_key.pkix_decode_cert(der, :plain)
    spki = :public_key.der_encode(:SubjectPublicKeyInfo, tbs(tbs, :subjectPublicKeyInfo))
    @prefix <> Base.encode64(:crypto.hash(:sha256, spki))
  end

  @doc "A pin as typed, checked for shape: `{:ok, pin}` or `:error`."
  def parse(text) when is_binary(text) do
    with @prefix <> encoded <- String.trim(text),
         {:ok, digest} when byte_size(digest) == 32 <- Base.decode64(encoded) do
      {:ok, @prefix <> Base.encode64(digest)}
    else
      _ -> :error
    end
  end

  def parse(_), do: :error

  @doc """
  The end of a pin, as it is shown to people to check by eye: the last
  eight characters, without base64's padding. The server shows its own
  this way, and a machine's runner and page show the machine's.
  """
  def tail(@prefix <> _ = pin), do: pin |> String.trim_trailing("=") |> String.slice(-8, 8)

  @doc """
  The TLS options that hold whoever answers to `pin`, on the side that
  dials: every certificate it shows must carry that key, checked inside
  the handshake. TLS 1.3 sends the server's certificate before asking for
  this side's, so one refused here never sees this side's certificate,
  and nothing is said to it. `refused`, given, is called with no
  arguments when that happens (to say so once, in plain words).
  """
  def held_to(pin, refused \\ nil),
    do: [
      verify: :verify_peer,
      cacerts: [],
      verify_fun: {&__MODULE__.pinned/3, {pin, refused}},
      # The caller says once what answered there; OTP would at every try.
      log_level: :error
    ]

  @doc false
  def pinned(_certificate, {:extension, _}, state), do: {:unknown, state}

  def pinned(certificate, _event, {pin, refused} = state) do
    if matches?(:public_key.pkix_encode(:OTPCertificate, certificate, :otp), pin) do
      {:valid, state}
    else
      if refused, do: refused.()
      {:fail, :not_the_server}
    end
  end

  @doc "Whether a DER certificate carries the key `pin` names. Constant time."
  def matches?(der, pin) when is_binary(der) and is_binary(pin) do
    mine = of_cert(der)
    byte_size(mine) == byte_size(pin) and :crypto.hash_equals(mine, pin)
  rescue
    _ -> false
  end
end
