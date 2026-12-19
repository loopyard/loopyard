defmodule LoopyardWeb.Models do
  @moduledoc """
  The models and efforts an agent can answer with, as people choose them:
  the agent's page, its model sheet and its message box all say them so.
  """
  use LoopyardWeb, :html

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

  # A live model's catalog label can differ from its formatted wire ID.
  # Prefer the exact ID, then a resolved alias, before comparing labels.
  def chosen(models, set, now) do
    choices = model_choices(models, set)

    cond do
      set not in [nil, "", "default"] ->
        set

      now in [nil, "", "default"] ->
        nil

      Enum.any?(choices, fn {_name, value} -> value == now end) ->
        now

      true ->
        Enum.find_value(models, fn model ->
          (model.value != "default" and model[:resolved] == now) && model.value
        end) ||
          Enum.find_value(choices, fn {name, value} -> name == model_name(now) && value end)
    end
  end

  # Until the new process answers, offer only its provider's models.
  def available(view),
    do: Loopyard.Inference.Session.available_models(view.session.provider, view.models)

  def model_choices(models, current) do
    listed = for m <- models, m.value != "default", do: {listed_name(m), m.value}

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

  attr :target, :string, default: nil
  attr :agent, :map, required: true
  attr :models, :list, required: true
  attr :model, :any, required: true
  attr :effort, :any, required: true

  def model_picker(assigns) do
    choices =
      for {name, value} <- model_choices(assigns.models, assigns.agent.model),
          do: {name, value, model_out(assigns.agent, name)}

    assigns =
      assign(assigns,
        choices: choices,
        size: if(assigns.target, do: "text-body", else: "text-lead")
      )

    ~H"""
    <p
      :if={@agent.inference.draining}
      role="status"
      class={["px-mid py-minor text-body", quiet_class()]}
    >
      Model choices will return when the agent is ready.
    </p>
    <%= unless @agent.inference.draining do %>
      <.menu_group label={@agent.inference.name <> " model"}>
        <.menu_choice
          :for={{name, value, limit} <- @choices}
          size={@size}
          on={value == @model}
          sub={limit}
          disabled={value != @model and limit != nil}
          phx-click={
            JS.push("model", value: %{"generation" => @agent.inference.token, "model" => value})
          }
          popovertarget={@target}
          popovertargetaction={@target && "hide"}
        >
          {name}
        </.menu_choice>
      </.menu_group>
      <.menu_group :if={@agent.inference.efforts != []} label="Effort">
        <.menu_choice
          :for={effort <- @agent.inference.efforts}
          size={@size}
          on={effort == @effort}
          phx-click={
            JS.push("effort", value: %{"generation" => @agent.inference.token, "effort" => effort})
          }
          popovertarget={@target}
          popovertargetaction={@target && "hide"}
        >
          {effort_name(effort)}
        </.menu_choice>
      </.menu_group>
      <.live_component
        :if={@agent.inference.controls != []}
        module={LoopyardWeb.SessionControls}
        id={(@target || "model-sheet") <> "-controls"}
        agent_id={@agent.id}
        session={@agent.inference}
        size={@size}
      />
    <% end %>
    """
  end
end
