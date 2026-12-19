defmodule Loopyard.Claude.Recovery do
  @behaviour Loopyard.Inference.Recovery
  @impl true
  def action(_, _), do: :targeted

  @impl true
  def request,
    do: Loopyard.Inference.Protocol.request("mcp_reconnect", %{"serverName" => "loopyard"})
end
