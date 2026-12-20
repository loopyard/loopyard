import Config

config :logger, :default_formatter, format: "$time [$level] $message\n"

# Tests never ask launchd: whether the runner starts at login is a stand-in
# that records what it would run (`LoopyardRunner.Login.Fake`).
if config_env() == :test,
  do: config(:loopyard_runner, login_system: LoopyardRunner.Login.Fake)
