import Config

# Everything a run writes to the system's temporary folder, and what it
# starts writes there, goes in one folder of the run's own, removed when it
# is over (`test/test_helper.exs`): names in tests are only unique within a
# run, and one that found an earlier run's file there read it as its own.
# Short, for the sockets that tests keep in it.
scratch = "/tmp/lyt-#{System.pid()}"

if System.get_env("LOOPYARD_TEST_SCRATCH") != scratch do
  File.rm_rf!(scratch)
  File.mkdir_p!(scratch)
  File.chmod!(scratch, 0o700)
  System.put_env(%{"TMPDIR" => scratch, "LOOPYARD_TEST_SCRATCH" => scratch})
end

# LOOPYARD_TEST_PORT moves the listener, for two checkouts testing at once;
# the range agents' ports are given moves with it, a thousand above, since
# a port test in one run cannot have a number the other run holds.
test_port = System.get_env("LOOPYARD_TEST_PORT")
test_ports = if test_port, do: String.to_integer(test_port) + 1000, else: 4960

config :loopyard,
  # A real listener: the runner link in tests dials it like any other runner.
  port: String.to_integer(test_port || "4942"),
  # A fresh, empty home for every run.
  home: Path.join(System.tmp_dir!(), "loopyard-test-#{System.os_time(:millisecond)}"),
  local_runner: false,
  # The name test requests ask for unless told otherwise (Phoenix.ConnTest).
  hosts: ["www.example.com"],
  # Not the range a server running on this machine uses.
  ports: test_ports..(test_ports + 19),
  claude_cmd: Path.expand("../test/support/fake_claude", __DIR__),
  # Tests do not ask Claude whether their made-up tokens work.
  check_accounts: false,
  # Nor renews a sign-in by itself (`Loopyard.SignIns`).
  sign_ins_every_ms: false,
  gemini_api: "http://127.0.0.1:9",
  # Nor ask the shop by themselves whether this server has a place.
  remote_renewal: false

config :logger, level: :warning

# What a machine takes is good as soon as it is said to be (`Keel.Stack`,
# `LoopyardRunner.Link`); the tests of that wait set their own.
config :keel, settle_ms: 0
config :loopyard_runner, settle_ms: 0
config :phoenix, :plug_init_mode, :runtime

# Opening the page to add an account does not start `claude setup-token`.
config :loopyard, sign_in_on_open: false

# A wait for a limit goes on the moment it resets, and tries again soon.
config :loopyard, wait_slack: 0, wait_retry: [300, 300]

# Alerts go to the test that asks for them, never to a sender.
config :loopyard, alerts_delivery: Loopyard.TestDelivery, alerts_settle_ms: 0

# Allow waits this long after a card appears (`LoopyardWeb.Asking`), so a
# card that moves under a finger is not allowed by it. Short in tests.
config :loopyard, asking_hold_ms: 50

# A headless provider exercises the real registration path without a live account.
config :loopyard, provider_modules: [Loopyard.TestProvider]

# Nothing in a test asks launchd or changes what this Mac starts at login
# (`LoopyardRunner.Login.Fake`).
config :loopyard_runner, login_system: LoopyardRunner.Login.Fake

# Nor the agents this Mac has: Loopyard's tools folder and Claude Code's
# own builds are scratch folders.
config :loopyard_runner,
  # The runner's own folder (stderr files, keepers' sockets) is a scratch
  # one of this run's, never ~/.loopyard-runner; short, for socket paths.
  state_dir: "/tmp/ly-test-runner-#{:os.getpid()}",
  tools_dir: Path.join(System.tmp_dir!(), "ly-test-tools"),
  claude_versions_dir: Path.join(System.tmp_dir!(), "ly-test-claude-versions"),
  # and nothing is fetched by itself: no daily look for a newer release,
  # and Anthropic's and Node's servers out of reach.
  roll_forward: false,
  claude_releases: "http://127.0.0.1:9/nowhere",
  antigravity_manifests: "http://127.0.0.1:9/nowhere",
  antigravity_releases: "http://127.0.0.1:9/nowhere",
  node_dist: "http://127.0.0.1:9/nowhere",
  npm_registry: "http://127.0.0.1:9/nowhere"

# The server looks for no release by itself (`Loopyard.Harnesses`); a test
# that wants a look sets `:harness_releases` and calls `check/0`.
config :loopyard, harness_every_ms: false

# A terminal whose page went away ends this long after, not 30 s.
config :loopyard, terminal_away_ms: 400

# Claude Code's own folder as the runner in this VM sees it: a move carries
# session records from and to it, and a test never reads or writes the
# real one of whoever runs the tests.
config :loopyard_runner,
  claude_dir: Path.join(System.tmp_dir!(), "loopyard-test-claude-#{System.pid()}")

# The machines of a test share one disk, so a worktree's repository "on the
# new machine" would be the one it leaves. Tests of joining turn this on.
config :loopyard_runner, pack_git: false

# Machines take this server's runner code as they attach, as the tests of
# each way of taking it expect: the roll that gives each machine its turn
# after a deploy (`Loopyard.Updates`) is turned on by the tests about it.
config :loopyard, update_roll: false

# A move that changes stage in a way `Loopyard.Moves.Stage` does not name
# stops the test, where a server would put the move back.
config :loopyard, move_stages_strict: true
