import Config

config :loopyard,
  # A real listener: the runner link in tests dials it like any other runner.
  port: 4942,
  # A fresh, empty home for every run.
  home: Path.join(System.tmp_dir!(), "loopyard-test-#{System.os_time(:millisecond)}"),
  local_runner: false,
  # Not the range a server running on this machine uses.
  ports: 4960..4979,
  claude_cmd: Path.expand("../test/support/fake_claude", __DIR__),
  # Tests do not ask Claude whether their made-up tokens work.
  check_accounts: false

config :logger, level: :warning
config :phoenix, :plug_init_mode, :runtime
