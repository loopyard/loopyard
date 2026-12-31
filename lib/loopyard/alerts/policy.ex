defmodule Loopyard.Alerts.Policy do
  @moduledoc """
  Who is told of an alert, and whether now: the only place that decides it.
  Rules say what is so; they never read a choice.

  Whether a kind is on for someone is one question, `on?/3`: the choices
  that apply, the narrowest first, and the first that says yes or no is the
  answer. Today a person chooses by kind (`Person.alerts`); a choice for
  one agent, or for everyone here, is one more line in `choices/3`.
  """
  alias Loopyard.{Agents, People}
  alias Loopyard.Alerts.Alert

  # Someone who used the agent's page this lately has seen it. After that a
  # page left open on a desk is no reason to say nothing.
  @seen_ms 2 * 60_000

  @doc """
  What to do about `alert`, open since `since`:

    * `{:tell, people ids}`
    * `:later`: too soon, or everyone it is for is looking at it
    * `:nobody`: nobody wants it (asked again next time: a choice can change)

  `seen` is `%{{person id, agent id} => ms}`, when each last used an
  agent's page.
  """
  def decide(%Alert{} = alert, rule, since, now, seen) do
    people = Enum.filter(audience(alert), &on?(rule, &1, alert.agents))

    cond do
      people == [] -> :nobody
      now - since < rule.wait_ms() -> :later
      true -> tell(Enum.reject(people, &looking?(&1, alert.agents, now, seen)))
    end
  end

  defp tell([]), do: :later
  defp tell(people), do: {:tell, Enum.map(people, & &1.id)}

  @doc """
  Who an alert is for: whoever last spoke to each of its agents, and the
  owners for an agent nobody here has spoken to since that was kept.
  """
  def audience(%Alert{agents: ids}) do
    spoke =
      for id <- ids do
        case Agents.get(id) do
          %{spoke: by} when is_binary(by) -> People.get(by)
          _ -> nil
        end
      end

    found = Enum.reject(spoke, &is_nil/1)
    owners = if nil in spoke or spoke == [], do: Enum.filter(People.list(), &People.owner?/1)
    Enum.uniq_by(found ++ (owners || []), & &1.id)
  end

  @doc "Whether `person` wants `rule`'s alerts about `agents`."
  def on?(rule, person, agents \\ []) do
    case Enum.find(choices(rule, person, agents), &is_boolean/1) do
      nil -> rule.on?()
      choice -> choice
    end
  end

  # The narrowest first.
  defp choices(rule, person, _agents), do: [(person.alerts || %{})[rule.kind()]]

  defp looking?(person, agents, now, seen) do
    Enum.any?(agents, fn agent ->
      case seen[{person.id, agent}] do
        at when is_integer(at) -> now - at < @seen_ms
        _ -> false
      end
    end)
  end
end
