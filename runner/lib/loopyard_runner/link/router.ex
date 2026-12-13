defmodule LoopyardRunner.Link.Router do
  @moduledoc """
  Every message a mothership sends over Hermetic, to `LoopyardRunner.Link`
  as its `Loopyard.Wire` term.
  """
  use Hermetic.Router, contract: Loopyard.Wire.Contract, role: :client
  require Loopyard.Wire.Contract

  Loopyard.Wire.Contract.routes(:client, &LoopyardRunner.Link.arrived/2)
end
