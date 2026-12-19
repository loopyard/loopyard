defmodule LoopyardRunner.Acp.Steering do
  @moduledoc """
  ACP v1 steering extension. Loopyard owns the next prompt if the active
  turn cannot take input. Only confirmed non-delivery is safe to retry.
  """

  def supported?(%{"_meta" => %{"steering" => %{"supported" => true}}}), do: true
  def supported?(_), do: false

  def params(session, blocks) do
    %{
      "sessionId" => session,
      "prompt" => blocks,
      "_meta" => %{"steering" => %{"idleBehavior" => "promptRequired"}}
    }
  end

  def outcome(%{"result" => %{"outcome" => "injected"}}), do: "accepted"
  def outcome(%{"result" => %{"outcome" => "promptRequired"}}), do: "deferred"
  def outcome(%{"result" => %{"outcome" => "failed"}}), do: "deferred"
  def outcome(%{"error" => %{"code" => code}}) when code in [-32601, -32602], do: "deferred"
  def outcome(_), do: "unknown"

  def receipt(n, status),
    do: {:loopyard, %{"type" => "steer_response", "of" => n, "status" => status}}
end
