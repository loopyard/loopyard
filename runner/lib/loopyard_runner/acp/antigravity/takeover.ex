defmodule LoopyardRunner.Acp.Antigravity.Takeover do
  @moduledoc """
  A second `session/prompt` in a running turn joins it: the first prompt is
  answered at once, as if it had ended, and the turn goes on as the second's.
  Loopyard sees the one turn it is.

  While a permission or a question is open the CLI refuses, and the turn
  stays the first prompt's: nothing was delivered, so the message waits.
  A turn that ended just as the message was sent is no different to tell,
  and need not be: the message starts the next one, told as the same turn.
  """
  @behaviour LoopyardRunner.Acp.Steering
  alias LoopyardRunner.Acp.{Messages, Steering, Translate, Usage}

  @impl true
  def supported?(_), do: true

  @impl true
  def send(t, n, blocks) do
    {t, flushed} = Messages.flush(t)
    old = t.prompting
    params = %{"sessionId" => t.session, "prompt" => blocks}
    {t, out} = Translate.call(t, "session/prompt", :prompt, params)
    new = t.next - 1
    {%{t | prompting: new, calls: Map.put(t.calls, old, {:overtaken, new, n})}, flushed ++ out}
  end

  @impl true
  def reply(t, {:overtaken, _, n}, m) do
    tokens = t.harness.tokens.tokens(get_in(m, ["result", "usage"]))

    {:halt, %{t | failed: nil, carried: Usage.add(t.carried, tokens)},
     [Steering.receipt(n, "accepted")]}
  end

  def reply(t, :prompt, %{"id" => id} = m) do
    case Enum.find(t.calls, &match?({_, {:overtaken, ^id, _}}, &1)) do
      nil ->
        {:cont, t, []}

      {old, {_, _, n}} when is_map_key(m, "error") ->
        {:halt, %{t | prompting: old, calls: Map.put(t.calls, old, :prompt)},
         [Steering.receipt(n, "deferred")]}

      {old, {_, _, n}} ->
        {:cont, %{t | calls: Map.delete(t.calls, old)}, [Steering.receipt(n, "accepted")]}
    end
  end

  def reply(t, _, _), do: {:cont, t, []}
end
