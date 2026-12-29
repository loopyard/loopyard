defmodule LoopyardRunner.Acp.Options do
  @moduledoc "An agent's settings, whose names are the ones Loopyard uses already."
  @doc "The options it reported, under Loopyard's names."
  @callback read([map()]) :: [map()]
  @doc "Its own name for one of them."
  @callback wire_id(binary()) :: binary()

  def read(options), do: options
  def wire_id(id), do: id
end
