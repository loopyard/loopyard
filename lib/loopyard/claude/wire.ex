defmodule Loopyard.Claude.Wire do
  @behaviour Loopyard.Inference.Wire
  alias Loopyard.Inference.{Protocol, StreamJSON}
  @impl true
  defdelegate decode(line), to: StreamJSON
  @impl true
  defdelegate encode(message), to: StreamJSON
  @impl true
  def initialize, do: Protocol.request("initialize", %{"hooks" => nil})
  @impl true
  defdelegate request(operation), to: StreamJSON
end
