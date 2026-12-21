defmodule LoopyardWeb.Models do
  @moduledoc """
  The models and efforts an agent can answer with, as people choose them:
  shared by the toolbar, native presentation and inspector.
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

  # A model by its name and version ("Opus 5.5"): the one set, else the one
  # Claude says it is using. Never "default": that names nothing.
  def model_label(models, set, now) do
    case chosen(models, set, now) do
      nil -> model_name(Enum.find([set, now], &(&1 not in [nil, "", "default"])))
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
    listed =
      for m <- models, m.value != "default", do: {Loopyard.Inference.Catalog.title(m), m.value}

    if current in [nil, "", "default"] or Enum.any?(listed, &(elem(&1, 1) == current)),
      do: listed,
      else: listed ++ [{model_name(current), current}]
  end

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

  # The account it is on, or while it moves, from where to where.
  # The destination already owns the agent while its new CLI starts.
  def moving_words(%{id: to, name: name}, _accounts, to), do: name

  def moving_words(account, accounts, to) when is_binary(to) do
    case Enum.find(accounts, &(&1.id == to)) do
      %{name: name} -> "#{account.name} → #{name}"
      _ -> account.name
    end
  end

  def moving_words(account, _accounts, _to), do: account.name

  attr :target, :string, default: nil
  attr :agent, :map, required: true
  attr :models, :list, required: true
  attr :model_now, :any, required: true
  attr :effort_now, :any, required: true
  attr :accounts, :list, default: []
  attr :status, :map, default: nil
  attr :spent, :list, default: []

  def model_picker(assigns) do
    choices =
      for {name, value} <- model_choices(assigns.models, assigns.agent.model),
          do: {name, value, model_out(assigns.agent, name)}

    assigns =
      assign(assigns,
        choices: choices,
        scope: assigns.target || "model-sheet",
        model: chosen(assigns.models, assigns.agent.model, assigns.model_now),
        effort: assigns.agent.effort || assigns.effort_now,
        account: Enum.find(assigns.accounts, &(&1.id == assigns.agent.account_id)),
        machine: assigns.status && Loopyard.Machines.get(assigns.agent.machine_id),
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
    <div :if={!@agent.inference.draining} data-inference-picker class={@size}>
      <.picker_field
        id={@scope <> "-model"}
        label="Model"
        value={model_label(@models, @agent.model, @model_now)}
      >
        <div role="menu" aria-label={@agent.inference.name <> " model"}>
          <.menu_choice
            :for={{name, value, limit} <- @choices}
            size={@size}
            on={value == @model}
            sub={limit}
            disabled={value != @model and limit != nil}
            phx-click={pick(@target, @agent.inference.token, "model", value)}
            popovertarget={@target}
            popovertargetaction={@target && "hide"}
          >
            {name}
          </.menu_choice>
        </div>
      </.picker_field>
      <.picker_field
        :if={@agent.inference.efforts != []}
        id={@scope <> "-effort"}
        label="Effort"
        value={@effort && effort_name(@effort)}
      >
        <div role="menu" aria-label="Effort">
          <.menu_choice
            :for={effort <- @agent.inference.efforts}
            size={@size}
            on={effort == @effort}
            phx-click={pick(@target, @agent.inference.token, "effort", effort)}
            popovertarget={@target}
            popovertargetaction={@target && "hide"}
          >
            {effort_name(effort)}
          </.menu_choice>
        </div>
      </.picker_field>
      <.picker_field
        :if={@account}
        id={@scope <> "-account"}
        label="Account"
        value={moving_words(@account, @accounts, @status[:moving])}
      >
        <.account_choices
          rows={LoopyardWeb.AgentAccountLive.choices(@accounts)}
          current={@account.id}
          moving={@status[:moving]}
          working={@status.phase == :working}
          popover={@target}
        />
      </.picker_field>
      <.link
        :if={@machine}
        navigate={~p"/machines/#{@machine.id}"}
        data-shell="push"
        data-picker-caption
        class={[
          "focus-ring flex min-h-11 items-center gap-near rounded-md px-mid py-minor",
          hover_class()
        ]}
      >
        <span>Machine</span>
        <span class={["ml-auto truncate", quiet_class()]}>{@machine.name || @machine.id}</span>
        <.line_icon
          name={:back}
          class={["h-3.5 w-3.5 shrink-0 rotate-180", faint_class()]}
          weight="2"
        />
      </.link>
      <.picker_field
        :if={@agent.inference.controls != []}
        id={@scope <> "-session"}
        label="Session settings"
        value=""
      >
        <.live_component
          module={LoopyardWeb.SessionControls}
          id={@scope <> "-controls"}
          agent_id={@agent.id}
          session={@agent.inference}
          size={@size}
          picker
        />
      </.picker_field>
      <.recent_usage :if={@spent != []} spent={@spent} />
    </div>
    """
  end

  # Tokens remain useful when a provider does not quote prices. This
  # measures the agent across changes of model, account or session.
  defp recent_usage(assigns) do
    now = Loopyard.now()
    total = Loopyard.Fleet.day_totals(assigns.spent, now)
    hours = Loopyard.Fleet.hourly(assigns.spent, now, :tokens)
    peak = max(Enum.max(hours), 1)

    assigns =
      assign(assigns,
        bars: Enum.map(hours, &(&1 / peak)),
        tokens: total.tokens,
        cost: api_cost(total.usd, total.unpriced, total.tokens)
      )

    ~H"""
    <div
      :if={@tokens > 0 || @cost}
      data-picker-caption
      data-agent-usage
      class={[
        "graph-host mt-minor flex items-center justify-between gap-mid border-t border-black/10 px-mid py-near text-meta tabular-nums dark:border-white/10",
        quiet_class()
      ]}
    >
      <div class="min-w-0">
        <p>This agent · Last 24 hours</p>
        <p class="font-medium text-neutral-900 dark:text-neutral-100">
          {count(@tokens)} tokens<span :if={@cost} title="API estimate"> · {@cost}</span>
        </p>
      </div>
      <.spark
        :if={@tokens > 0}
        bars={@bars}
        label="Tokens by hour over the last 24 hours"
        class="h-8 w-20 shrink-0"
      />
    </div>
    """
  end

  # A web choice dismisses the popover. The sheet stays available for
  # another adjustment, starting back at the current values.
  defp pick(target, token, key, value) do
    change = JS.push(key, value: %{"generation" => token, key => value})

    if target,
      do: change,
      else: JS.dispatch(change, "click", to: "#model-sheet-#{key}[open] > summary")
  end
end
