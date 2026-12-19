defmodule Loopyard.Inference.Credentials do
  @moduledoc "Provider-specific credential parsing and optional remote account checks."
  @callback parse(binary()) :: {:ok, binary(), binary() | nil} | {:error, binary()}
  @callback check(binary()) :: {:ok | {:refused | :error, binary()}, map() | nil}
  @optional_callbacks check: 1

  def check(module, token), do: module.check(token)

  def checkable?(module),
    do: Code.ensure_loaded?(module) and function_exported?(module, :check, 1)
end
