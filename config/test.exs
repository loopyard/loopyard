import Config

config :loopyard,
  # A real listener: the runner link in tests dials it like any other runner.
  # LOOPYARD_TEST_PORT moves it, for two checkouts testing at once.
  port: String.to_integer(System.get_env("LOOPYARD_TEST_PORT", "4942")),
  # A fresh, empty home for every run.
  home: Path.join(System.tmp_dir!(), "loopyard-test-#{System.os_time(:millisecond)}"),
  local_runner: false,
  # The name test requests ask for unless told otherwise (Phoenix.ConnTest).
  hosts: ["www.example.com"],
  # Not the range a server running on this machine uses.
  ports: 4960..4979,
  claude_cmd: Path.expand("../test/support/fake_claude", __DIR__),
  # Tests do not ask Claude whether their made-up tokens work.
  check_accounts: false

config :logger, level: :warning
config :phoenix, :plug_init_mode, :runtime

# Opening the page to add an account does not start `claude setup-token`.
config :loopyard, sign_in_on_open: false
