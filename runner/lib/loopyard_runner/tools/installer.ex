defmodule LoopyardRunner.Tools.Installer do
  @moduledoc "A runner can install and enumerate a tool independently of the server."
  @callback versions() :: [{binary(), binary()}]
  @callback install(binary() | nil, (binary() -> term())) :: {:ok, binary()} | {:error, binary()}
  @callback roll_forward() :: :ok
end
