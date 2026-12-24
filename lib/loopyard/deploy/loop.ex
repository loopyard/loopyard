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

  A wait that cannot be cut short (a write to someone slow, an answer that
  comes when a viewer has room) is asked for apart from the waiting:
  `hand/2` and `ask/3` give a request, and `answer/1` waits for it a while.

      :waiting -> __MODULE__.sent(request, state)
  """

  @doc "How long a loop waits in a call before it goes round."
  def wait_ms, do: 2_000

  @doc "Call the GenServer `pid` with `message`: a request, for `answer/1`."
  def hand(pid, message), do: {:call, :gen_server.send_request(pid, message)}

  @doc """
  Run `module.fun(args)` in a process of its own: a request, for `answer/1`.
  A library's function, never one of ours, or that process is what holds the
  old code.
  """
  def ask(module, fun, args), do: {:run, :erpc.send_request(node(), module, fun, args)}

  @doc """
  What came of a request: `{:ok, answer}`, `:gone` (who was asked ended), or
  `:waiting` after `wait_ms/0`, to be asked for again with the same request.
  """
  def answer({:call, request}) do
    case :gen_server.wait_response(request, wait_ms()) do
      {:reply, answer} -> {:ok, answer}
      :timeout -> :waiting
      {:error, _} -> :gone
    end
  end

  def answer({:run, request}) do
    case :erpc.wait_response(request, wait_ms()) do
      {:response, answer} -> {:ok, answer}
      :no_response -> :waiting
    end
  end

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
