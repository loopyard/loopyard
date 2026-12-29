import Config

config :logger, :default_formatter, format: "$time [$level] $message\n"

# Tests never ask launchd: whether the runner starts at login is a stand-in
# that records what it would run (`LoopyardRunner.Login.Fake`).
if config_env() == :test,
  do: config(:loopyard_runner, login_system: LoopyardRunner.Login.Fake)

# Nor does one touch the agents this Mac has: Loopyard's tools folder and
# Claude Code's own builds are scratch folders under /tmp.
if config_env() == :test,
  do:
    config(:loopyard_runner,
      # The runner's own folder (stderr files, keepers' sockets) is a
      # scratch one of this run's; short, for socket paths.
      state_dir: "/tmp/ly-test-runner-#{:os.getpid()}",
      tools_dir: Path.join(System.tmp_dir!(), "ly-test-tools"),
      claude_versions_dir: Path.join(System.tmp_dir!(), "ly-test-claude-versions"),
      # and nothing is fetched from Anthropic's or Node's servers.
      claude_releases: "http://127.0.0.1:9/nowhere",
      antigravity_manifests: "http://127.0.0.1:9/nowhere",
      antigravity_releases: "http://127.0.0.1:9/nowhere",
      node_dist: "http://127.0.0.1:9/nowhere",
      npm_registry: "http://127.0.0.1:9/nowhere"
    )

# Only os_mon's cpu_sup, for each core's use (`LoopyardRunner.OS.per_cpu/0`):
# its memory and disk watchers would raise alarms nobody reads.
config :os_mon, start_memsup: false, start_disksup: false, start_os_sup: false
