import Config

# Where Loopyard 2 keeps everything it owns: accounts and their tokens,
# machines, and each agent's record. Separate from V1's ~/.loopyard on purpose.
home =
  System.get_env("LOOPYARD_HOME") || Application.get_env(:loopyard, :home) ||
    Path.expand("~/.loopyard2")

config :loopyard, home: home

if config_env() != :test do
  port = String.to_integer(System.get_env("LOOPYARD_PORT") || "4040")

  # Loopback unless told otherwise. A phone reaches it over a private network
  # (Tailscale, a tunnel) by setting LOOPYARD_BIND to that interface's address.
  bind = System.get_env("LOOPYARD_BIND") || "127.0.0.1"
  {:ok, ip} = bind |> String.to_charlist() |> :inet.parse_address()

  # The signing secret is made once and kept with the rest of the state.
  secret_file = Path.join(home, "secret_key_base")

  secret =
    case File.read(secret_file) do
      {:ok, secret} when byte_size(secret) >= 64 ->
        String.trim(secret)

      _ ->
        File.mkdir_p!(home)
        File.chmod(home, 0o700)
        secret = 48 |> :crypto.strong_rand_bytes() |> Base.url_encode64()
        File.write!(secret_file, secret)
        File.chmod!(secret_file, 0o600)
        secret
    end

  config :loopyard, LoopyardWeb.Endpoint,
    http: [ip: ip, port: port],
    secret_key_base: secret,
    check_origin: :conn,
    server: true

  config :loopyard,
    port: port,
    password: System.get_env("LOOPYARD_PASSWORD"),
    exposed: ip not in [{127, 0, 0, 1}, {0, 0, 0, 0, 0, 0, 0, 1}]
end
