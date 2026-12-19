defmodule Loopyard.Inference.Delivery do
  @moduledoc "Input while a turn runs. An adapter can temporarily withdraw steering."
  @callback available?(map()) :: boolean()
  @callback during_turn() :: :send | :steer

  defmodule Stream do
    @behaviour Loopyard.Inference.Delivery
    def available?(_), do: true
    def during_turn, do: :send
  end

  defmodule Acknowledged do
    @behaviour Loopyard.Inference.Delivery
    def available?(caps), do: caps["steering"] == true and caps["deferred"] != true
    def during_turn, do: :steer
  end
end
