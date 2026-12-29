defmodule LoopyardRunner.Acp.Checkpoint do
  @moduledoc "Opening a session: a new one, one to go on from, or an earlier turn of one."

  @callback supported?(initialized :: map()) :: boolean()
  @doc "The turn's end this update names, or nil."
  @callback cursor(update :: map()) :: binary() | nil
  @doc "The request that goes on from `fork_at`, or `:refused`."
  @callback fork(opts :: map()) :: {binary(), map()} | :refused

  # A plain resume would bring back the very messages a rewind removed.
  def open(%{fork_at: _}, _part, false), do: :refused
  def open(%{fork_at: _} = opts, part, true), do: part.fork(opts)
  def open(%{resume: id}, _, _) when is_binary(id), do: {"session/resume", %{"sessionId" => id}}
  def open(_, _, _), do: {"session/new", %{}}
end

defmodule LoopyardRunner.Acp.Checkpoint.None do
  @moduledoc "No way back to an earlier turn: Loopyard rebuilds the conversation instead."
  @behaviour LoopyardRunner.Acp.Checkpoint
  def supported?(_), do: false
  def cursor(_), do: nil
  def fork(_), do: :refused
end
