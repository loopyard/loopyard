defmodule LoopyardRunner.Acp.Antigravity.Unprompted do
  @moduledoc """
  Gemini speaks when a daemon it left running ends, with no prompt to
  answer and so nothing that says it is done. A while of quiet, with no
  step open, is the end of a turn of its own. Should it only have been
  thinking, what follows is one more.
  """
  use LoopyardRunner.Acp.Steps
  alias LoopyardRunner.Acp.Translate

  @quiet 3_000
  @begins ~w(agent_message_chunk agent_thought_chunk tool_call)
  @goes_on ["tool_call_update", "usage_update" | @begins]

  @impl true
  def update(%{prompting: nil, own: nil} = t, %{"sessionUpdate" => kind} = u)
      when kind in @begins,
      do: heard(%{t | own: %{ref: nil, usage: nil, inside: false}}, u)

  def update(%{prompting: nil, own: %{inside: false}} = t, %{"sessionUpdate" => kind} = u)
      when kind in @goes_on,
      do: heard(t, u)

  def update(_, _), do: :pass

  # `inside`: the rest of the bridge reads the update as it does any.
  defp heard(t, u) do
    {t, out} = Translate.stream_update(put_in(t.own.inside, true), u)
    ref = make_ref()
    usage = get_in(u, ["_meta", "antigravity", "turnUsage"]) || t.own.usage
    {%{t | own: %{ref: ref, usage: usage, inside: false}}, out ++ [{:quiet, @quiet, ref}]}
  end
end
