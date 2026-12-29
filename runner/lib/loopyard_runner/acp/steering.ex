defmodule LoopyardRunner.Acp.Steering do
  @moduledoc """
  A message for a turn that is running. Loopyard owns the next prompt when
  the turn cannot take it, so every one is answered with a receipt:
  "accepted", "deferred" (surely not delivered, safe to send again) or
  "unknown".
  """
  @type t :: map()

  @callback supported?(initialized :: map()) :: boolean()
  @doc "Send it. The turn is running and has not been stopped."
  @callback send(t, n :: integer(), blocks :: [map()]) :: {t, list()}
  @doc "An answer from the agent, seen before anything else reads it."
  @callback reply(t, kind :: term(), message :: map()) ::
              {:halt, t, list()} | {:cont, t, list()}

  def receipt(n, status),
    do: {:loopyard, %{"type" => "steer_response", "of" => n, "status" => status}}
end

defmodule LoopyardRunner.Acp.Steering.None do
  @moduledoc "No way in: a message waits for the turn to end."
  @behaviour LoopyardRunner.Acp.Steering
  def supported?(_), do: false
  def send(t, n, _), do: {t, [LoopyardRunner.Acp.Steering.receipt(n, "deferred")]}
  def reply(t, _, _), do: {:cont, t, []}
end
