defmodule Aural do
  @moduledoc """
  A low sound to work to, made here and streamed. See the README.

  `Aural.Plug` serves it; `Aural.Channel` is the one process that makes it
  while anyone listens; `Aural.Synth` is the sound itself.
  """

  @doc "How many are listening now."
  defdelegate listeners, to: Aural.Channel
end
