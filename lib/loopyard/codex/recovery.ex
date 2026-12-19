defmodule Loopyard.Codex.Recovery do
  @behaviour Loopyard.Inference.Recovery
  @impl true
  def action(caps, session) do
    # The adapter reloads *all* failed MCP servers and can open a sign-in.
    with true <- :commands in session.features,
         %{hint: hint} <- Loopyard.Inference.Commands.find(caps, "/mcp"),
         true <- String.contains?(hint, "reconnect") do
      {:command, "/mcp reconnect",
       "Reconnect all disconnected Codex tool servers? Some may ask you to sign in."}
    else
      _ -> nil
    end
  end
end
