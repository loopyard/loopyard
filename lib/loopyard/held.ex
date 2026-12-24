defmodule Loopyard.Held do
  @moduledoc """
  Holds the writes to the home's files still while a deploy's migrate
  steps run beside the server (`Loopyard.Deploy`).

  One process holds; everyone else's `Loopyard.write_private!/2` and
  `Loopyard.Settings` wait until it lets go, a few milliseconds as a rule.
  A holder that died, or ten seconds, lets everyone through.
  """

  @key __MODULE__
  @most_ms 10_000

  @doc "Run `fun` with every other process's writes held."
  def while(fun) do
    :persistent_term.put(@key, self())

    try do
      fun.()
    after
      :persistent_term.erase(@key)
    end
  end

  @doc "Wait until nobody else holds."
  def wait(left \\ @most_ms) do
    case :persistent_term.get(@key, nil) do
      nil ->
        :ok

      pid when pid == self() ->
        :ok

      pid ->
        if left > 0 and Process.alive?(pid) do
          Process.sleep(5)
          wait(left - 5)
        else
          :ok
        end
    end
  end
end
