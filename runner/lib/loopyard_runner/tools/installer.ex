defmodule LoopyardRunner.Tools.Installer do
  @moduledoc "A runner can install and enumerate a tool independently of the server."
  @callback title() :: binary()
  @callback versions() :: [{binary(), binary()}]
  @callback install(binary() | nil, (binary() -> term())) :: {:ok, binary()} | {:error, binary()}
  @callback roll_forward() :: :ok
  @doc "Keep versions where the tool's own updater cannot take them."
  @callback keep() :: :ok
  @doc "What to add to the environment of a process that runs the tool."
  @callback run_env() :: [{binary(), binary()}]
  @optional_callbacks keep: 0, run_env: 0
end
