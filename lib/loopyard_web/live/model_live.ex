defmodule LoopyardWeb.ModelLive do
  @moduledoc """
  The model and effort an agent works with, in a sheet the native app draws
  itself (`data-shell="sheet"`, `shell:sheet` `fit`), as iOS's own pickers
  are: a tick beside the one in force, and a tap that changes it at once.
  The chat under the sheet hears the change. In a browser the chat's own
  menu over the message box does this; here it is a page that leads back.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.Agents
  alias LoopyardWeb.AgentLive

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Loopyard.id?(id) && Agents.get(id) do
      %{archived: false} ->
        if connected?(socket), do: Agents.subscribe(id)
        {:ok, socket |> assign(id: id, page_title: "Model") |> load()}

      _ ->
        {:ok, push_navigate(socket, to: ~p"/")}
    end
  end

  defp load(socket) do
    view = Agents.summary(socket.assigns.id)

    assign(socket,
      agent: view.agent,
      models: view.models,
      model: AgentLive.chosen(view.models, view.agent.model, view.model_now),
      effort: view.agent.effort || view[:effort_now]
    )
  end

  @impl true
  def handle_event("model", %{"model" => model}, socket) do
    Agents.set_model(socket.assigns.id, model)
    {:noreply, load(socket)}
  end

  def handle_event("effort", %{"effort" => effort}, socket) do
    Agents.set_effort(socket.assigns.id, effort)
    {:noreply, load(socket)}
  end

  @impl true
  def handle_info({:agent_view, _id}, socket), do: {:noreply, load(socket)}
  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <%!-- Not `shell:sheet` `fit` yet: Hyperkit 0.15.0 drew the page outside
    a fit sheet on a phone (the page at the top of the screen, the sheet
    empty below). A full sheet until that is fixed. --%>
    <div id="model-sheet" data-shell-present="sheet" class="mx-auto max-w-md px-4 pb-6 pt-2">
      <%!-- Done: closes the sheet in the app; a page shown as a whole window
      (or in a browser) goes back to the chat with it. --%>
      <div class="flex items-center gap-3 px-3 pb-2 pt-1">
        <h1 class="min-w-0 flex-1 text-title font-semibold">Model</h1>
        <a
          href={~p"/agents/#{@id}"}
          data-shell="dismiss"
          data-dismiss
          class={[
            "focus-ring inline-flex min-h-11 items-center rounded-lg px-3 text-body font-semibold",
            tone_class(:live)
          ]}
        >
          Done
        </a>
      </div>
      <.sheet_choice
        :for={{name, value} <- AgentLive.model_choices(@models, @agent.model)}
        event="model"
        key="model"
        value={value}
        on={value == @model}
      >
        {name}
      </.sheet_choice>
      <h2 class="placard px-3 pb-1 pt-5">Effort</h2>
      <.sheet_choice
        :for={effort <- Agents.efforts()}
        event="effort"
        key="effort"
        value={effort}
        on={effort == @effort}
      >
        {AgentLive.effort_name(effort)}
      </.sheet_choice>
    </div>
    """
  end

  attr :event, :string, required: true
  attr :key, :string, required: true
  attr :value, :string, required: true
  attr :on, :boolean, required: true
  slot :inner_block, required: true

  defp sheet_choice(assigns) do
    ~H"""
    <button
      type="button"
      role="menuitemradio"
      aria-checked={to_string(@on)}
      phx-click={JS.push(@event, value: %{@key => @value})}
      class={[
        "focus-ring flex min-h-12 w-full items-center gap-2 rounded-xl px-3 text-left text-lead",
        hover_class(),
        @on && "font-semibold"
      ]}
    >
      <span class="min-w-0 flex-1 truncate">{render_slot(@inner_block)}</span>
      <span :if={@on} class="text-brand-iris dark:text-brand-iris-bright" aria-hidden="true">✓</span>
    </button>
    """
  end
end
