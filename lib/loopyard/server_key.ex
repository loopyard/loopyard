defmodule Loopyard.ServerKey do
  @moduledoc """
  This server's identity: one key, made the first time it is needed and kept
  in the home (`tls/key.pem`, owner-only), and a self-signed certificate for
  it (`tls/cert.pem`).

  Nothing trusts the certificate because of who signed it. Runners and the
  app know the server by the pin of its key (`Loopyard.Pin`), which they are
  given once (the join command, pairing) and check on every connection after
  that, whatever address they reached it at. The key is never replaced by
  itself: a new key means every runner and device has to be told again, so
  making one is a deliberate act, not a side effect.

  Plain HTTP stays on loopback, where nothing crosses a network. Everywhere
  else the server speaks only TLS with this key (`Loopyard.Application`).
  """

  require Record

  @hrl "public_key/include/OTP-PUB-KEY.hrl"
  for {macro, name} <- [
        tbs: :OTPTBSCertificate,
        signature_algorithm: :SignatureAlgorithm,
        validity: :Validity,
        spki: :OTPSubjectPublicKeyInfo,
        key_algorithm: :PublicKeyAlgorithm,
        attribute: :AttributeTypeAndValue,
        ec_point: :ECPoint,
        ec_private_key: :ECPrivateKey,
        extension: :Extension,
        basic_constraints: :BasicConstraints
      ] do
    Record.defrecordp(macro, name, Record.extract(name, from_lib: @hrl))
  end

  @ec_public_key {1, 2, 840, 10045, 2, 1}
  @secp256r1 {1, 2, 840, 10045, 3, 1, 7}
  @ecdsa_sha256 {1, 2, 840, 10045, 4, 3, 2}
  @common_name {2, 5, 4, 3}
  @subject_alt_name {2, 5, 29, 17}
  @key_usage {2, 5, 29, 15}
  @basic_constraints {2, 5, 29, 19}
  @ext_key_usage {2, 5, 29, 37}
  @server_auth {1, 3, 6, 1, 5, 5, 7, 3, 1}
  @acme_identifier {1, 3, 6, 1, 5, 5, 7, 1, 31}

  # DER by hand, for the one structure made here that way.
  @oid_ec_public_key <<0x06, 0x07, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01>>
  @oid_secp256r1 <<0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07>>
  @oid_ecdsa_sha256 <<0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02>>
  @oid_extension_request <<0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x09, 0x0E>>
  @oid_san <<0x06, 0x03, 0x55, 0x1D, 0x11>>

  def dir, do: Loopyard.path("tls")
  def keyfile, do: Path.join(dir(), "key.pem")
  def certfile, do: Path.join(dir(), "cert.pem")

  @doc """
  Make the key and certificate if there are none. Returns `:ok`. A key
  without its certificate gets a new certificate for the same key, so the
  pin does not change.
  """
  def ensure! do
    # Nothing to make is the usual case, and takes no lock. Making is one
    # at a time: two callers finding no key must not each make one (the
    # second would replace the key the first's certificate was made for).
    if ready?() do
      backup(File.read!(keyfile()))
      :ok
    else
      :global.trans({{__MODULE__, :make}, self()}, &make!/0, [node()])
    end
  end

  defp ready? do
    match?({:ok, _}, read_key()) and File.regular?(certfile()) and current?()
  end

  defp make! do
    File.mkdir_p!(dir())
    File.chmod!(dir(), 0o700)

    key =
      case read_key() do
        {:ok, key} ->
          backup(File.read!(keyfile()))
          key

        # None yet: made. A key that is there but cannot be read is never
        # replaced: every device knows this server by it, so a new one
        # would turn every app away as a stranger. Stopping says what to
        # look at instead.
        {:error, :enoent} ->
          Loopyard.SignInLog.note("server-key-made", tail: "new")
          key = :public_key.generate_key({:namedCurve, @secp256r1})
          pem = :public_key.pem_encode([:public_key.pem_entry_encode(:ECPrivateKey, key)])
          Loopyard.write_private!(keyfile(), pem)
          backup(pem)
          File.rm(certfile())
          key

        {:error, reason} ->
          raise "#{keyfile()} could not be read (#{reason}). " <>
                  "Every device knows this server by it, so it is not replaced. " <>
                  "If it is damaged, #{keyfile()}.1 is a copy of the key this server last used; " <>
                  "to start over with a new key (every device then has to be allowed again), move both away."
      end

    unless File.regular?(certfile()) and current?() do
      names = names()
      {der, until} = self_signed(key, names)

      Loopyard.write_private!(
        certfile(),
        :public_key.pem_encode([{:Certificate, der, :not_encrypted}])
      )

      Loopyard.write_private!(notefile(), Jason.encode!(%{"names" => names, "until" => until}))
    end

    :ok
  end

  # What the certificate was made for, kept beside it: the names and
  # addresses in it and when it runs out.
  defp notefile, do: Path.join(dir(), "cert.json")

  # A certificate is made again, for the same key, when this machine has an
  # address or name that is not in it, or it is within a month of running
  # out. Otherwise it is left alone: a browser that was told to go on past
  # its warning remembers that certificate, and a new one would ask again.
  defp current? do
    with {:ok, json} <- File.read(notefile()),
         {:ok, %{"names" => kept, "until" => until}} <- Jason.decode(json) do
      names() -- kept == [] and until - System.os_time(:second) > 30 * 86_400
    else
      _ -> false
    end
  end

  @doc """
  The names and addresses this machine answers to, which go in the
  certificate: `localhost`, its host name, and every address it has.
  """
  def names do
    {:ok, host} = :inet.gethostname()
    host = host |> to_string() |> String.downcase()
    short = host |> String.split(".") |> hd()

    addresses =
      case :inet.getifaddrs() do
        {:ok, interfaces} ->
          for {_name, facts} <- interfaces,
              {:addr, {_, _, _, _} = ip} <- facts,
              do: ip |> :inet.ntoa() |> to_string()

        _ ->
          ["127.0.0.1"]
      end

    Enum.uniq(["localhost", short, short <> ".local", host] ++ Enum.sort(addresses))
  end

  @doc "The certificate, DER-encoded. Made first if there is none."
  def cert do
    :ok = ensure!()
    [{:Certificate, der, _}] = certfile() |> File.read!() |> :public_key.pem_decode()
    der
  end

  @doc """
  The certificate shown through the relay, made afresh for the same key:
  `{file, der}`. It names nothing about this machine, where the one for the
  network lists its host name and every address it has, which is nobody
  else's to read. The pin is of the key, so it is the same for both.
  """
  def remote_cert! do
    :ok = ensure!()
    {:ok, key} = read_key()
    {der, _until} = self_signed(key, ["loopyard"])
    file = Path.join(dir(), "remote-cert.pem")
    Loopyard.write_private!(file, :public_key.pem_encode([{:Certificate, der, :not_encrypted}]))
    {file, der}
  end

  @doc """
  A certificate that proves this server answers for `name` to a certificate
  authority (ACME's TLS-ALPN-01, RFC 8737): its own, for this key, naming
  `name` and carrying `digest` (of the authority's challenge) in the
  extension kept for that. DER.
  """
  def proof_cert(name, digest) when byte_size(digest) == 32 do
    {:ok, key} = read_key()

    {der, _until} =
      self_signed(key, [name], [
        extension(extnID: @acme_identifier, critical: true, extnValue: <<4, 32, digest::binary>>)
      ])

    der
  end

  @doc """
  A request for a certificate for this server's own key and `names`
  (PKCS#10, DER): what a certificate authority signs. The key signs the
  request and goes nowhere, so the pin of what comes back is this server's.
  """
  def request(names) do
    {:ok, ec_private_key(publicKey: public) = key} = read_key()

    alternatives = for name <- names, into: "", do: der(0x82, name)
    extensions = seq(seq(@oid_san <> der(0x04, seq(alternatives))))
    attributes = der(0xA0, seq(@oid_extension_request <> der(0x31, extensions)))
    spki = seq(seq(@oid_ec_public_key <> @oid_secp256r1) <> der(0x03, <<0, public::binary>>))
    info = seq(<<2, 1, 0>> <> seq("") <> spki <> attributes)
    signature = :public_key.sign(info, :sha256, key)
    seq(info <> seq(@oid_ecdsa_sha256) <> der(0x03, <<0, signature::binary>>))
  end

  @doc """
  A secret worked out from this server's key for `purpose`, or nil when
  there is no key. It goes with the key: what it vouches for is good
  exactly while the server is the one the app knows by that key, and a
  new key (a new server, as far as the app goes) makes a new secret.
  Never written anywhere; nothing about the key can be learnt from it.
  """
  def secret(purpose) when is_binary(purpose) do
    with {:ok, key} <- read_key() do
      Plug.Crypto.KeyGenerator.generate(ec_private_key(key, :privateKey), "loopyard " <> purpose,
        length: 32
      )
    else
      _ -> nil
    end
  end

  @doc "This server's key, for signing with."
  def key do
    {:ok, key} = read_key()
    key
  end

  defp seq(body), do: der(0x30, body)

  defp der(tag, body) when byte_size(body) < 128, do: <<tag, byte_size(body)>> <> body

  defp der(tag, body) do
    size = :binary.encode_unsigned(byte_size(body))
    <<tag, 0x80 + byte_size(size)>> <> size <> body
  end

  @doc "The pin runners and devices know this server by (`Loopyard.Pin`)."
  def pin do
    # Pages show it as they draw, so it is worked out once for a key file as
    # it stands, not read off the disk (and this machine's addresses with it)
    # each time. A new key is another file as far as this goes.
    at = {keyfile(), with({:ok, stat} <- File.stat(keyfile(), time: :posix), do: stat.mtime)}

    case :persistent_term.get(__MODULE__, nil) do
      {^at, pin} ->
        pin

      _ ->
        pin = Loopyard.Pin.of_cert(cert())

        with {_, mtime} when is_integer(mtime) <- at,
             do: :persistent_term.put(__MODULE__, {at, pin})

        pin
    end
  end

  @doc "The end of the key, as it is shown to people to check by eye."
  def tail, do: pin() |> String.replace_suffix("=", "") |> String.slice(-8, 8)

  @doc "Whether the server is speaking TLS on a network address now."
  def serving? do
    Keyword.has_key?(Application.get_env(:loopyard, LoopyardWeb.Endpoint, []), :https)
  end

  defp read_key do
    with {:ok, pem} <- File.read(keyfile()),
         [entry] <- :public_key.pem_decode(pem),
         ec_private_key() = key <- :public_key.pem_entry_decode(entry) do
      {:ok, key}
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, "not a key"}
    end
  rescue
    _ -> {:error, "not a key"}
  end

  # `key.pem.1` is always the key in use, for putting back by hand. One
  # that differs (the key was replaced on purpose) is kept aside, named by
  # when it was moved, rather than written over.
  defp backup(pem) do
    copy = keyfile() <> ".1"

    case File.read(copy) do
      {:ok, ^pem} ->
        :ok

      {:ok, _older} ->
        File.rename!(copy, keyfile() <> ".#{System.os_time(:second)}")
        Loopyard.write_private!(copy, pem)

      _ ->
        Loopyard.write_private!(copy, pem)
    end
  end

  # A certificate for `key`, signed by itself. Nothing trusts it for who
  # signed it; clients that know the server check the pin of its key. It is
  # still made the way Apple's and other browsers' rules ask of any server
  # certificate (the names and addresses it is for, marked for server use,
  # good for just over a year), because a browser going on past its warning
  # is much better behaved with one that is well formed. Returns the DER and
  # when it runs out, in seconds since the epoch.
  defp self_signed(key, names, more \\ []) do
    ec_private_key(publicKey: public) = key
    subject = {:rdnSequence, [[attribute(type: @common_name, value: {:utf8String, "Loopyard"})]]}
    serial = 16 |> :crypto.strong_rand_bytes() |> :binary.decode_unsigned()
    now = System.os_time(:second)
    until = now + 397 * 86_400

    alternatives =
      Enum.map(names, fn name ->
        case name |> String.to_charlist() |> :inet.parse_address() do
          {:ok, ip} -> {:iPAddress, ip |> Tuple.to_list() |> :erlang.list_to_binary()}
          _ -> {:dNSName, String.to_charlist(name)}
        end
      end)

    tbs =
      tbs(
        version: :v3,
        serialNumber: serial,
        signature: signature_algorithm(algorithm: @ecdsa_sha256, parameters: :asn1_NOVALUE),
        issuer: subject,
        subject: subject,
        validity: validity(notBefore: time(now - 86_400), notAfter: time(until)),
        subjectPublicKeyInfo:
          spki(
            algorithm:
              key_algorithm(algorithm: @ec_public_key, parameters: {:namedCurve, @secp256r1}),
            subjectPublicKey: ec_point(point: public)
          ),
        extensions: [
          extension(extnID: @subject_alt_name, critical: false, extnValue: alternatives),
          extension(extnID: @ext_key_usage, critical: false, extnValue: [@server_auth]),
          extension(extnID: @key_usage, critical: true, extnValue: [:digitalSignature]),
          extension(
            extnID: @basic_constraints,
            critical: true,
            extnValue: basic_constraints(cA: false, pathLenConstraint: :asn1_NOVALUE)
          )
          | more
        ]
      )

    {:public_key.pkix_sign(tbs, key), until}
  end

  defp time(seconds) do
    {{year, month, day}, {hour, minute, second}} =
      :calendar.gregorian_seconds_to_datetime(seconds + 62_167_219_200)

    text =
      :io_lib.format("~4..0w~2..0w~2..0w~2..0w~2..0w~2..0wZ", [
        year,
        month,
        day,
        hour,
        minute,
        second
      ])

    {:generalTime, List.flatten(text)}
  end
end
