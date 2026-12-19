# :claude_cli runs the real Claude Code CLI: `mix test --only claude_cli`.
# :harness_browser uses WebKit against the isolated server. See test/harness.mjs.
# Tests against a real relay need the relay, which is a separate program
# (`relay_for_tests` in mix.exs).
ExUnit.start(
  exclude:
    [:claude_cli, :remake_signed_in, :harness_browser] ++
      if(Code.ensure_loaded?(Relay.Server), do: [], else: [:relay])
)
