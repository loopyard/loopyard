defmodule Relay.Key do
  @moduledoc """
  Keys, and what is done with them: a P-256 key with a self-signed
  certificate, the pin of a certificate's key (curl's `sha256//…`, the same
  text Loopyard's runners and apps use), and signing a challenge to prove a
  key is held.

  Nothing here is new cryptography: `:public_key` and `:crypto` do all of
  it.
  """
  require Record

  @hrl "public_key/include/OTP-PUB-KEY.hrl"
  for {macro, name} <- [
        tbs: :OTPTBSCertificate,
        otp_cert: :OTPCertificate,
        signature_algorithm: :SignatureAlgorithm,
        validity: :Validity,
        spki: :OTPSubjectPublicKeyInfo,
        key_algorithm: :PublicKeyAlgorithm,
        attribute: :AttributeTypeAndValue,
        ec_point: :ECPoint,
        ec_private_key: :ECPrivateKey,
        plain_cert: :Certificate,
        plain_tbs: :TBSCertificate
      ] do
    Record.defrecordp(macro, name, Record.extract(name, from_lib: @hrl))
  end

  @ec_public_key {1, 2, 840, 10045, 2, 1}
  @secp256r1 {1, 2, 840, 10045, 3, 1, 7}
  @ecdsa_sha256 {1, 2, 840, 10045, 4, 3, 2}
  @common_name {2, 5, 4, 3}

  @doc """
  The key and certificate kept in `dir` (`key.pem`, `cert.pem`, owner-only),
  made if there are none: `%{key: ec_private_key, cert: der, keyfile:,
  certfile:}`.
  """
  def ensure!(dir, name \\ "Relay") do
    File.mkdir_p!(dir)
    File.chmod!(dir, 0o700)
    keyfile = Path.join(dir, "key.pem")
    certfile = Path.join(dir, "cert.pem")

    key =
      case read_key(keyfile) do
        {:ok, key} ->
          key

        :error ->
          key = :public_key.generate_key({:namedCurve, @secp256r1})
          private!(keyfile, pem(:public_key.pem_entry_encode(:ECPrivateKey, key)))
          File.rm(certfile)
          key
      end

    unless File.regular?(certfile),
      do: private!(certfile, pem({:Certificate, self_signed(key, name), :not_encrypted}))

    %{key: key, cert: read_cert!(certfile), keyfile: keyfile, certfile: certfile}
  end

  @doc "A key and certificate read from files someone else made."
  def read!(keyfile, certfile) do
    {:ok, key} = read_key(keyfile)
    %{key: key, cert: read_cert!(certfile), keyfile: keyfile, certfile: certfile}
  end

  @doc "The pin of a DER certificate's key."
  def pin(der) when is_binary(der) do
    plain_cert(tbsCertificate: tbs) = :public_key.pkix_decode_cert(der, :plain)
    info = :public_key.der_encode(:SubjectPublicKeyInfo, plain_tbs(tbs, :subjectPublicKeyInfo))
    "sha256//" <> Base.encode64(:crypto.hash(:sha256, info))
  end

  @doc "Whether `der` carries the key `pin` names."
  def pinned?(der, pin) when is_binary(der) and is_binary(pin) do
    mine = pin(der)
    byte_size(mine) == byte_size(pin) and :crypto.hash_equals(mine, pin)
  rescue
    _ -> false
  end

  def pinned?(_, _), do: false

  @doc "Sign `message` with a private key."
  def sign(message, key), do: :public_key.sign(message, :sha256, key)

  @doc "Whether `signature` over `message` was made by the key in the DER certificate."
  def signed?(message, signature, der) do
    otp_cert(tbsCertificate: tbs) = :public_key.pkix_decode_cert(der, :otp)

    spki(algorithm: key_algorithm(parameters: params), subjectPublicKey: point) =
      tbs(tbs, :subjectPublicKeyInfo)

    :public_key.verify(message, :sha256, signature, {point, params})
  rescue
    _ -> false
  end

  defp read_key(file) do
    with {:ok, text} <- File.read(file),
         [entry] <- :public_key.pem_decode(text),
         ec_private_key() = key <- :public_key.pem_entry_decode(entry) do
      {:ok, key}
    else
      _ -> :error
    end
  end

  defp read_cert!(file) do
    [{:Certificate, der, _}] = file |> File.read!() |> :public_key.pem_decode()
    der
  end

  defp pem(entry), do: :public_key.pem_encode([entry])

  defp private!(file, bytes) do
    File.write!(file, bytes)
    File.chmod!(file, 0o600)
  end

  defp self_signed(key, name) do
    ec_private_key(publicKey: public) = key
    subject = {:rdnSequence, [[attribute(type: @common_name, value: {:utf8String, name})]]}
    {{year, _, _}, _} = :calendar.universal_time()

    tbs(
      version: :v3,
      serialNumber: 16 |> :crypto.strong_rand_bytes() |> :binary.decode_unsigned(),
      signature: signature_algorithm(algorithm: @ecdsa_sha256, parameters: :asn1_NOVALUE),
      issuer: subject,
      subject: subject,
      validity:
        validity(
          notBefore: {:generalTime, ~c"#{year - 1}0101000000Z"},
          notAfter: {:generalTime, ~c"#{year + 50}0101000000Z"}
        ),
      subjectPublicKeyInfo:
        spki(
          algorithm:
            key_algorithm(algorithm: @ec_public_key, parameters: {:namedCurve, @secp256r1}),
          subjectPublicKey: ec_point(point: public)
        ),
      extensions: :asn1_NOVALUE
    )
    |> :public_key.pkix_sign(key)
  end
end
