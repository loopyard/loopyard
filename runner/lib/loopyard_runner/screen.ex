defmodule LoopyardRunner.Screen do
  @moduledoc """
  Sharing the machine's screen: named, not built. A way of doing it says
  whether it can here (`available?/0`) and carries a stream as a shell
  does (`LoopyardRunner.Shell`). No system's profile has one yet, so every
  machine says `"unsupported"`, or `"refused"` when started with
  `--no-screen`.
  """

  @callback available?() :: boolean()

  @doc "No way of sharing a screen exists yet."
  def accept(_way, _id, _params), do: {:refuse, :unsupported}
end
