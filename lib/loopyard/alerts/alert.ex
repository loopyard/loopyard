defmodule Loopyard.Alerts.Alert do
  @moduledoc """
  One thing that has stopped agents and that a person can put right, as a
  rule (`Loopyard.Alerts.Rule`) sees it now.

  `key` names the problem itself: while a rule goes on giving the same key
  it is the same problem, told once. A question answered and another asked
  are two. `cause` is what is behind it when that can come and go (a disk
  at the edge of full): one cause is not told again for `Rule.rest_ms/0`.
  """
  @enforce_keys [:kind, :key, :title, :text, :path]
  @type t :: %__MODULE__{}
  defstruct [:kind, :key, :cause, :title, :text, :path, agents: []]
end
