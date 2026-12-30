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
      nil ->
        model_name(Enum.find([set, now], &(&1 not in [nil, "", "default"])))

      value ->
        Enum.find_value(model_choices(models, value), fn {name, v} -> v == value && name end)
    end
  end

  # A live model's catalog label can differ from its formatted wire ID.
  # Prefer the exact ID, then a resolved alias, before comparing labels.
  def chosen(models, set, now) do
    choices = model_choices(models, set)

    cond do
      # Set to one the session does not list, while it answers with one it
      # does: an account is not given every model (Google gives Neon to
      # some plans only), and the page says what is really at work.
      set not in [nil, "", "default"] and not listed?(models, set) and listed?(models, now) ->
        now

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

  defp listed?(models, value), do: Enum.any?(models, &(&1.value == value))

  # Until the new process answers, offer only its provider's models.
  def available(view),
    do: Loopyard.Inference.Session.available_models(view.session.provider, view.models)

  @doc """
  What a model is for, in a line under its name ("Most capable, for
  complex work"), as its provider describes it; nil when it does not.
  """
  def model_line(models, value) do
    case Enum.find(models, &(&1.value == value)) do
      nil -> nil
      model -> Loopyard.Inference.Catalog.line(model) || known_line(model)
    end
  end

  # A model its provider listed without a word about it: the line our own
  # list keeps for the same model, by its name ("Opus 5.5").
  defp known_line(model) do
    title = Loopyard.Inference.Catalog.title(model)

    Enum.find_value(Loopyard.Inference.Providers.all(), fn provider ->
      catalog = provider[:catalog]
      known = if catalog, do: catalog.fallback(), else: []
      Enum.find_value(known, &(&1[:title] == title && &1[:line]))
    end)
  end

  def model_choices(models, current) do
    listed =
      for m <- models, m.value != "default", do: {Loopyard.Inference.Catalog.title(m), m.value}

    if current in [nil, "", "default"] or Enum.any?(listed, &(elem(&1, 1) == current)),
      do: listed,
      else: listed ++ [{model_name(current), current}]
  end

  @doc """
  Choices (maps with `:title`) split for a list: the newest of each family
  first, in the order given, then the older ones by name (a family's
  newest of them first). The model in use stays with the newest, where its
  check is seen; a title with no version is never called older.
  """
  def newest_first(choices, current) do
    newest =
      choices
      |> Enum.group_by(&(family(&1.title) || {:own, &1.title}))
      |> Map.new(fn {_, same} -> {Enum.max_by(same, &version(&1.title)).value, true} end)

    {top, older} =
      Enum.split_with(choices, &(newest[&1.value] || &1.value == current || !family(&1.title)))

    {top, Enum.sort(older, &by_name/2)}
  end

  defp by_name(a, b) do
    case {family(a.title), family(b.title)} do
      {same, same} -> version(a.title) >= version(b.title)
      {fa, fb} -> fa <= fb
    end
  end

  defp family(title) do
    case Regex.run(~r/^(.*\S)\s+\d+(?:\.\d+)*$/, title) do
      [_, family] -> family
      _ -> nil
    end
  end

  defp version(title) do
    case Regex.run(~r/\s(\d+(?:\.\d+)*)$/, title) do
      [_, v] -> v |> String.split(".") |> Enum.map(&String.to_integer/1)
      _ -> []
    end
  end

  @doc """
  A model at a limit of its own on the agent's account, said for a picker:
  "Limit reached · back in 3 days". Nil when it is free to pick.
  """
  def model_out(agent, name) do
    if id = agent.account_id, do: limit(Loopyard.Accounts.get(id), name)
  end

  def limit(account, name) do
    if at = Loopyard.Accounts.model_back(account, name) do
      "Limit reached · back " <> LoopyardWeb.UI.Words.until(div(at, 1000))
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

  # A mnemonic, shared by the form and the live switcher. The provider's
  # catalog alone determines the choices, labels, order and availability.
  @symbols %{
    "astra" => :polar_star,
    "sol" => :sun,
    "opus" => :waves,
    "sonnet" => :quill,
    "fable" => :book,
    "haiku" => :peaks
  }
  def symbol(title) do
    title
    |> String.downcase()
    |> String.split(~r/[^a-z]+/)
    |> Enum.find_value(:layers, &@symbols[&1])
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :options, :list, required: true
  attr :value, :string, required: true
  attr :name, :string, default: nil
  attr :target, :string, default: nil
  attr :token, :string, default: nil

  @doc "The same models as form radios before creation and immediate choices in a chat."
  def model_grid(assigns) do
    # Cards for the newest of each family (and the one chosen); a grid of
    # every version ever offered was a wall. The side column's list keeps
    # the older ones, behind More models.
    {options, older} = newest_first(assigns.options, assigns.value)

    assigns =
      assign(assigns,
        options: options,
        compact: length(options) > 4,
        # Only where a choice takes at once (a menu): a form's radios keep
        # to the newest.
        older: if(assigns.name, do: [], else: older)
      )

    ~H"""
    <div>
      <div
        id={@id}
        role={if @name, do: "radiogroup", else: "menu"}
        aria-label={@label}
        data-model-grid
        data-picker-caption
        class="grid grid-cols-2 gap-near"
      >
        <%= for option <- @options do %>
          <% on = @value == option.value %>
          <% disabled = !on && !!option[:limit] %>
          <%= if @name do %>
            <label class="min-w-0 cursor-pointer last:odd:col-span-2">
              <input
                type="radio"
                name={@name}
                value={option.value}
                checked={on}
                disabled={disabled}
                class="sr-only"
              />
              <.model_face option={option} compact={@compact} />
            </label>
          <% else %>
            <button
              type="button"
              class="focus-ring min-w-0 rounded-xl text-left last:odd:col-span-2"
              role="menuitemradio"
              aria-checked={to_string(on)}
              disabled={disabled}
              phx-click={JS.push("model", value: %{generation: @token, model: option.value})}
              popovertarget={@target}
              popovertargetaction={@target && "hide"}
            >
              <.model_face option={option} compact={@compact} />
            </button>
          <% end %>
        <% end %>
      </div>
      <%!-- Older versions, behind More models, by name: opened by the reader,
    and it stays open (`JS.toggle`). --%>
      <div :if={@older != []} class="pt-near">
        <button
          type="button"
          id={@id <> "-more"}
          aria-expanded="false"
          aria-controls={@id <> "-older"}
          class={[
            "focus-ring flex min-h-9 w-full items-center gap-near rounded-lg px-near text-left text-body coarse:min-h-11",
            quiet_class(),
            hover_class()
          ]}
          phx-click={
            JS.toggle(to: "#" <> @id <> "-older")
            |> JS.toggle_attribute({"aria-expanded", "true", "false"})
            |> JS.toggle_class("rotate-180", to: "#" <> @id <> "-more-sign")
          }
        >
          <span class="min-w-0 flex-1">More models</span>
          <span id={@id <> "-more-sign"} class="flex size-4 items-center justify-center">
            <.line_icon name={:down} class="size-4" />
          </span>
        </button>
        <div id={@id <> "-older"} class="hidden">
          <button
            :for={option <- @older}
            type="button"
            role="menuitemradio"
            aria-checked="false"
            disabled={!!option[:limit]}
            class={[
              "focus-ring flex min-h-9 w-full items-center gap-near rounded-lg px-near text-left text-body disabled:opacity-50 coarse:min-h-11",
              hover_class()
            ]}
            phx-click={JS.push("model", value: %{generation: @token, model: option.value})}
            popovertarget={@target}
            popovertargetaction={@target && "hide"}
          >
            <.line_icon name={symbol(option.title)} class={["size-4", quiet_class()]} />
            <span class="min-w-0 flex-1 truncate">{option.title}</span>
            <span :if={option[:limit]} class={["text-meta", tone_class(:warn)]}>Limit reached</span>
          </button>
        </div>
      </div>
    </div>
    """
  end

  defp model_face(assigns) do
    ~H"""
    <span class={[
      "model-face flex h-full min-h-11 items-center gap-near rounded-xl px-mid py-near",
      !@compact && "flex-wrap",
      surface_link_class()
    ]}>
      <.line_icon name={symbol(@option.title)} class={if @compact, do: "size-5", else: "size-6"} />
      <span class={[
        "model-check ml-auto flex size-5 shrink-0 items-center justify-center rounded-full",
        @compact && "order-last"
      ]}>
        <.line_icon name={:check} class="size-3.5" weight="3" />
      </span>
      <span class={[
        "min-w-0 text-body leading-tight [overflow-wrap:anywhere]",
        if(@compact, do: "flex-1", else: "w-full")
      ]}>
        <span class="font-semibold">{@option.title}</span>
        <span :if={@option[:limit]} class={["block text-meta", tone_class(:warn)]}>
          {@option.limit}
        </span>
      </span>
    </span>
    """
  end

  attr :account, :map, required: true
  attr :name, :string, required: true

  @doc "An account and its actual weekly usage, if the provider has reported it."
  def account_face(assigns) do
    row = LoopyardWeb.AgentAccountLive.account_choice(assigns.account)
    provider = Loopyard.Inference.Providers.for_account(assigns.account)
    assigns = assign(assigns, used: row.used, provider: provider, word: row.word)

    ~H"""
    <LoopyardWeb.UI.Home.provider_mark icon={@provider[:icon]} />
    <span class="min-w-0 flex-1 truncate font-medium">{@name}</span>
    <span
      :if={@word && @word != "Not read yet"}
      class={["text-meta", tone_class(if @word == "Needs sign-in", do: :bad, else: :warn)]}
    >
      {@word}
    </span>
    <span
      :if={!@word && is_number(@used)}
      class={[
        "flex shrink-0 items-center gap-near text-meta tabular-nums",
        tone_class(quota_tone(@used))
      ]}
    >
      <.fill class="w-12" used={@used} tone={quota_tone(@used)} label="Week used" />
      {percent_text(@used)}%
    </span>
    """
  end

  def effort_level(assigns) do
    assigns = assign(assigns, :index, Enum.find_index(assigns.levels, &(&1 == assigns.value)))

    ~H"""
    <span :if={@index != nil} aria-hidden="true" class="inline-flex h-4 shrink-0 items-end gap-px">
      <span
        :for={n <- 0..(length(@levels) - 1)}
        class={["w-1 rounded-sm bg-current", n > @index && "opacity-20"]}
        style={"height: #{round(100 * (n + 1) / length(@levels))}%"}
      />
    </span>
    """
  end

  attr :target, :string, default: nil
  attr :agent, :map, required: true
  attr :models, :list, required: true
  attr :model_now, :any, required: true
  attr :effort_now, :any, required: true
  attr :accounts, :list, default: []
  attr :status, :map, default: nil
  attr :spent, :list, default: []

  def model_picker(assigns) do
    model = chosen(assigns.models, assigns.agent.model, assigns.model_now)

    choices =
      for {name, value} <- model_choices(assigns.models, model),
          do: %{title: name, value: value, limit: model_out(assigns.agent, name)}

    assigns =
      assign(assigns,
        choices: choices,
        scope: assigns.target || "model-sheet",
        model: model,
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
        :if={@account}
        id={@scope <> "-account"}
        label="Account"
        value={@account.name}
      >
        <:face>
          <.account_face
            account={@account}
            name={moving_words(@account, @accounts, @status[:moving])}
          />
        </:face>
        <.account_choices
          rows={LoopyardWeb.AgentAccountLive.choices(@accounts)}
          current={@account.id}
          moving={@status[:moving]}
          working={@status.phase == :working}
          popover={@target}
        />
      </.picker_field>
      <div :if={@choices != []} data-picker-caption class="px-mid py-near">
        <.model_grid
          id={@scope <> "-model"}
          label={@agent.inference.name <> " model"}
          value={@model}
          options={@choices}
          token={@agent.inference.token}
          target={@target}
        />
      </div>
      <.picker_field
        :if={@agent.inference.efforts != []}
        id={@scope <> "-effort"}
        label="Effort"
        value={@effort && effort_name(@effort)}
      >
        <:face>
          <.effort_level levels={@agent.inference.efforts} value={@effort} />
          <span aria-hidden="true">Effort</span>
          <span class={["ml-auto truncate", quiet_class()]}>
            {if @effort, do: effort_name(@effort), else: "Choose"}
          </span>
        </:face>
        <div role="menu" aria-label="Effort">
          <.menu_choice
            :for={effort <- @agent.inference.efforts}
            size={@size}
            on={effort == @effort}
            phx-click={pick_effort(@target, @agent.inference.token, effort)}
            popovertarget={@target}
            popovertargetaction={@target && "hide"}
          >
            <span class="flex items-center gap-mid">
              <.effort_level levels={@agent.inference.efforts} value={effort} />
              {effort_name(effort)}
            </span>
          </.menu_choice>
        </div>
      </.picker_field>
      <.picker_field
        :if={@machine}
        id={@scope <> "-machine"}
        label="Machine"
        value={@machine.name || @machine.id}
        phx-click="read"
        phx-target={"##{@scope}-usage"}
      >
        <:face>
          <.line_icon name={:laptop} class="size-5" />
          <span class="truncate">{@machine.name || @machine.id}</span>
        </:face>
        <.live_component
          module={LoopyardWeb.MachineUsage}
          id={@scope <> "-usage"}
          machine={@machine}
          path={@agent.folder}
        />
      </.picker_field>
      <.picker_field
        :if={@agent.inference.controls != []}
        id={@scope <> "-session"}
        label="Session settings"
        value=""
      >
        <:face>
          <.line_icon name={:gear} class="size-5" />
          <span aria-hidden="true">Session settings</span>
        </:face>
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
  defp pick_effort(target, token, value) do
    change = JS.push("effort", value: %{generation: token, effort: value})

    if target,
      do: change,
      else: JS.dispatch(change, "click", to: "#model-sheet-effort[open] > summary")
  end
end
