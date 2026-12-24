defmodule LoopyardRunner.Tools.Installer do
  @moduledoc """
  One piece of a harness Loopyard installs and keeps up to date on a
  machine, independently of the server (`LoopyardRunner.Tools`): its
  versions here, how to install one, and how to learn the newest.
  """
  @callback title() :: binary()
  @callback versions() :: [{binary(), binary()}]
  @callback install(binary() | nil, (binary() -> term())) :: {:ok, binary()} | {:error, binary()}
  @doc """
  The newest release, as its maker publishes it: `{:ok, version}` or
  `{:error, text}`. Without it, the daily update installs `nil` (the newest).
  """
  @callback latest() :: {:ok, binary()} | {:error, binary()}
  @doc """
  The newest release, learned without anything installed (no npm, no
  Node): what the mothership asks each piece for once a day
  (`Loopyard.Harnesses`). Without it, `latest/0` is asked.
  """
  @callback release() :: {:ok, binary()} | {:error, binary()}
  @doc "Bring what the tool runs on (a runtime Loopyard fetched) up to date."
  @callback refresh((binary() -> term())) :: :ok | {:error, binary()}
  @doc "Keep versions where the tool's own updater cannot take them."
  @callback keep() :: :ok
  @doc "What to add to the environment of a process that runs the tool."
  @callback run_env() :: [{binary(), binary()}]
  @doc """
  Whether the program at `path` runs here: its version command answers.
  What a machine brought up to date shows of a version the mothership
  names (`LoopyardRunner.Tools.runs/0`). Without it, nothing is said.
  """
  @callback runs?(binary()) :: boolean()
  @optional_callbacks latest: 0, release: 0, refresh: 1, keep: 0, run_env: 0, runs?: 1
end
