defmodule Loopyard.Deploy.Loop do
  @moduledoc """
  For a process that is a loop of our own around `receive`, rather than a
  GenServer: how it moves to the new code after a deploy.

  Such a loop calls itself within its module, so it would run the code it
  started with for as long as it lives, and the VM keeps only one old
  version of a module: the second deploy would find it in the way. So it
  calls `mark/0` once and takes one more message:

      :new_code -> __MODULE__.loop(state)

  The call with the module's name is what moves it. A loop that waits in a
  call instead (`recv`, `accept`) waits at most `wait_ms/0` at a time and
  goes round the same way.
  """

  @doc "How long a loop waits in a call before it goes round."
  def wait_ms, do: 2_000

  @doc "Say this process takes `:new_code`."
  def mark, do: Process.put(:loopyard_loop, true)

  @doc "Tell every such process there is new code."
  def nudge do
    for pid <- Process.list(),
        {:dictionary, words} <- [Process.info(pid, :dictionary)],
        List.keyfind(words, :loopyard_loop, 0) == {:loopyard_loop, true},
        do: send(pid, :new_code)

    :ok
  end
end
