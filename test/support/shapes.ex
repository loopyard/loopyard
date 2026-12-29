defmodule Loopyard.Shapes do
  @moduledoc """
  Holds the server's long-lived processes to the shape of state they
  declare (`Loopyard.StateVersion`) while a test works them: what a state
  holds only for a moment, a move or a pause, is not there in a server at
  rest (`Loopyard.StateVersionsTest`). `watch/0` in a test's setup looks
  every few milliseconds until the test is over, and fails it for a state
  that is not what its module says.
  """

  import ExUnit.Callbacks, only: [on_exit: 1]

  @modules [
    Loopyard.Agents.Server,
    Loopyard.Moves.Queue,
    Loopyard.Moves.Sources,
    Loopyard.Moves.Turns,
    Loopyard.Updates
  ]

  def watch do
    pid = spawn(fn -> look([]) end)

    on_exit(fn ->
      send(pid, {:over, self()})

      receive do
        {:wrong, []} -> :ok
        {:wrong, wrong} -> raise "states not as declared:\n" <> Enum.join(Enum.uniq(wrong), "\n")
      after
        5_000 -> raise "the states were not looked at"
      end
    end)
  end

  defp look(wrong) do
    receive do
      {:over, to} -> send(to, {:wrong, wrong})
    after
      10 -> look(Enum.take(Enum.uniq(found() ++ wrong), 20))
    end
  end

  defp found do
    for module <- @modules,
        pid <- Loopyard.Deploy.Alive.of(module),
        text = wrong(module, pid),
        do: text
  end

  defp wrong(module, pid) do
    declared = Loopyard.StateVersion.of(module)
    state = :sys.get_state(pid, 1_000)

    unless Loopyard.StateVersion.shaped?(declared, state) do
      inner =
        for {key, keys} <- declared.inner, is_map(state[key]), do: differs(key, keys, state[key])

      "#{inspect(module)}: " <> Enum.join([differs(:state, declared.keys, state) | inner], "; ")
    end
  catch
    :exit, _ -> nil
  end

  defp differs(name, keys, map) do
    has = Map.keys(map)
    "#{name} also has #{inspect(has -- keys)} and lacks #{inspect(keys -- has)}"
  end
end
