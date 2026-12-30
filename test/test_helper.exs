# :claude_cli runs the real Claude Code CLI: `mix test --only claude_cli`.
# :codex_cli requests and cancels a device code without signing in.
# :harness_cli checks installed executables in disposable homes without a model turn.
# :harness_browser uses WebKit against the isolated server. See test/harness.mjs.
# Tests against a real relay need the relay, which is a separate program
# (`relay_for_tests` in mix.exs).
ExUnit.start(
  exclude:
    [:claude_cli, :codex_cli, :remake_signed_in, :harness_browser, :harness_cli] ++
      if(Code.ensure_loaded?(Relay.Server), do: [], else: [:relay])
)

# Whatever a test left held by a keeper ends with the run, and so does the
# run's scratch runner folder (config/test.exs): a keeper outlives the VM
# by design, so a test run must not leave one behind.
ExUnit.after_suite(fn _ ->
  LoopyardRunner.Procs.end_all()
  File.rm_rf(LoopyardRunner.state_dir())
  if dir = System.get_env("LOOPYARD_TEST_SCRATCH"), do: File.rm_rf(dir)
end)
