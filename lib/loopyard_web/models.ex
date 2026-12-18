defmodule LoopyardWeb.Models do
  @moduledoc """
  The models and efforts an agent can answer with, as people choose them:
  the agent's page, its model sheet and its message box all say them so.
  """
  import LoopyardWeb.UI.Words, only: [model_name: 1]

  @doc "Only display an effort that applies to the active model."
  def for_session(view) do
    choices = view.session.efforts
    agent = Map.put(view.agent, :inference, view.session)
    agent = if agent.effort in choices, do: agent, else: %{agent | effort: nil}
    {agent, if(view[:effort_now] in choices, do: view[:effort_now])}
  end

  @doc "An effort as it is said: `Extra high`, `Medium`."
  def effort_name("xhigh"), do: "Extra high"
  def effort_name(effort), do: String.capitalize(effort)

  # The model and effort in force, as short as they go: "Opus 5.5 · High".
  def using(models, agent, model_now, effort_now) do
    [
      model_label(models, agent.model, model_now),
      (agent.effort || effort_now) |> then(&(&1 && effort_name(&1)))
    ]
    |> Enum.filter(& &1)
    |> case do
      [] -> "Choose a model"
      parts -> Enum.join(parts, " · ")
    end
  end

  # A model by its name and version ("Opus 5.5"): the one set, else the one
  # Claude says it is using. Never "default": that names nothing.
  def model_label(models, set, now) do
    case chosen(models, set, now) do
      nil -> model_name(if(set in [nil, ""], do: now, else: set))
      value -> Enum.find_value(model_choices(models, set), fn {name, v} -> v == value && name end)
    end
  end

  # Which of the choices holds: the one set, else the one that is the model
  # Claude says it is using.
  def chosen(models, set, now) do
    choices = model_choices(models, set)

    cond do
      set not in [nil, "", "default"] -> set
      true -> Enum.find_value(choices, fn {name, value} -> name == model_name(now) && value end)
    end
  end

  # Until the new process answers, offer only its provider's models.
  def available(%{models: [], agent: agent}) do
    agent.account_id
    |> Loopyard.Accounts.get()
    |> LoopyardWeb.AgentsLive.models()
    |> Enum.map(&%{value: &1.value, name: &1.title})
  end

  def available(view), do: view.models

  # Claude's own list once it is running, each by name and version; before
  # that, the short list an agent is made with. The agent's own model is
  # there too if neither has it.
  def model_choices(models, current) do
    listed =
      case for(m <- models, m.value != "default", do: {listed_name(m), m.value}) do
        [] -> for(m <- LoopyardWeb.AgentsLive.models(), do: {m.title, m.value})
        named -> named
      end

    if current in [nil, "", "default"] or Enum.any?(listed, &(elem(&1, 1) == current)),
      do: listed,
      else: listed ++ [{model_name(current), current}]
  end

  # "Opus 5.5": what the name resolves to, else the start of Claude's own
  # line about it, else what Claude calls it.
  defp listed_name(%{resolved: resolved}) when is_binary(resolved), do: model_name(resolved)

  defp listed_name(%{description: line} = model) when is_binary(line),
    do:
      line
      |> String.split(" · ", parts: 2)
      |> hd()
      |> then(&if(&1 == "", do: model.name, else: &1))

  defp listed_name(model), do: model.name

  @doc """
  A model at a limit of its own on the agent's account, said for a picker:
  "Limit reached · back in 3 days". Nil when it is free to pick.
  """
  def model_out(agent, name) do
    with id when is_binary(id) <- agent.account_id,
         %Loopyard.Account{} = account <- Loopyard.Accounts.get(id),
         at when is_integer(at) <- Loopyard.Accounts.model_back(account, name) do
      "Limit reached · back " <> LoopyardWeb.UI.Words.until(div(at, 1000))
    else
      _ -> nil
    end
  end
end
