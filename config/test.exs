import Config

# A real listener: the runner link in tests dials it like any other runner.
config :loopyard, LoopyardWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4942],
  secret_key_base: String.duplicate("test-secret-", 8),
  server: true

config :loopyard,
  # A fresh, empty home for every run.
  home: Path.join(System.tmp_dir!(), "loopyard-test-#{System.os_time(:millisecond)}"),
  local_runner: false,
  claude_cmd: Path.expand("../test/support/fake_claude", __DIR__)

config :logger, level: :warning
config :phoenix, :plug_init_mode, :runtime
