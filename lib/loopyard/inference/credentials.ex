defmodule Loopyard.Inference.Credentials do
  @moduledoc "Provider-specific credential parsing and optional remote account checks."
  @callback parse(binary()) :: {:ok, binary(), binary() | nil} | {:error, binary()}
  # `:untested` is a credential the provider has no way to ask about.
  @callback check(binary()) :: {:ok | :untested | {:refused | :error, binary()}, map() | nil}
  @optional_callbacks check: 1

  def check(module, token), do: module.check(token)

  def checkable?(module),
    do: Code.ensure_loaded?(module) and function_exported?(module, :check, 1)
end
