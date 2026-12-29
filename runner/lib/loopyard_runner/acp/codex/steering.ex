defmodule LoopyardRunner.Acp.Codex.Steering do
  @moduledoc """
  codex-acp's steering extension: a request of its own, answered with what
  became of the message. Only confirmed non-delivery is safe to retry, and
  an answer that never comes is "unknown" (`LoopyardRunner.Acp` waits for it).
  """
  @behaviour LoopyardRunner.Acp.Steering
  alias LoopyardRunner.Acp.{Messages, Steering, Translate}

  @impl true
  def supported?(%{"_meta" => %{"steering" => %{"supported" => true}}}), do: true
  def supported?(_), do: false

  @impl true
  def send(t, n, blocks) do
    {t, flushed} = Messages.flush(t)

    {t, out} =
      Translate.call(t, "_session/steering", {:steer, n}, %{
        "sessionId" => t.session,
        "prompt" => blocks,
        "_meta" => %{"steering" => %{"idleBehavior" => "promptRequired"}}
      })

    {t, flushed ++ out}
  end

  @impl true
  def reply(t, {:steer, n}, m), do: {:halt, t, [Steering.receipt(n, outcome(m))]}
  def reply(t, _, _), do: {:cont, t, []}

  defp outcome(%{"result" => %{"outcome" => "injected"}}), do: "accepted"
  defp outcome(%{"result" => %{"outcome" => "promptRequired"}}), do: "deferred"
  defp outcome(%{"result" => %{"outcome" => "failed"}}), do: "deferred"
  defp outcome(%{"error" => %{"code" => code}}) when code in [-32601, -32602], do: "deferred"
  defp outcome(_), do: "unknown"
end
