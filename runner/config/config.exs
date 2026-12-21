import Config

config :logger, :default_formatter, format: "$time [$level] $message\n"

# Tests never ask launchd: whether the runner starts at login is a stand-in
# that records what it would run (`LoopyardRunner.Login.Fake`).
if config_env() == :test,
  do: config(:loopyard_runner, login_system: LoopyardRunner.Login.Fake)

# Only os_mon's cpu_sup, for each core's use (`LoopyardRunner.OS.per_cpu/0`):
# its memory and disk watchers would raise alarms nobody reads.
config :os_mon, start_memsup: false, start_disksup: false, start_os_sup: false
