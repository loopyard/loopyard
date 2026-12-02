defmodule LoopyardRunner do
  @moduledoc """
  The runner: a small program on each machine that starts processes for a
  mothership, carries their input and output, cleans up after them and reports
  vitals. It does not know what the processes are.

  It is configured by application environment (set from `LOOPYARD_URL`,
  `LOOPYARD_RUNNER_TOKEN` or `LOOPYARD_RUNNER_TOKEN_FILE`, and
  `LOOPYARD_MACHINE` in `config/runtime.exs`). Without a URL it starts idle,
  which is how the mothership can depend on this project for `Loopyard.Wire`
  without also becoming a runner.
  """

  @doc "Where the runner keeps its few files (stderr of running processes)."
  def state_dir do
    Application.get_env(:loopyard_runner, :state_dir) ||
      Path.join(System.user_home() || System.tmp_dir!(), ".loopyard-runner")
  end

  @doc "The link settings, or nil when this runner has no mothership to dial."
  def link do
    case Application.get_env(:loopyard_runner, :url) do
      url when is_binary(url) and url != "" ->
        [
          url: url,
          token: Application.get_env(:loopyard_runner, :token) || "",
          machine: Application.get_env(:loopyard_runner, :machine) || "runner"
        ]

      _ ->
        nil
    end
  end
end
