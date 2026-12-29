defmodule LoopyardRunner.Acp.Codex.Limits do
  @moduledoc "The ChatGPT plan's windows are the pool named `codex`."
  alias LoopyardRunner.Acp.Usage
  def limits(params), do: Usage.limits(params, "codex")
end
