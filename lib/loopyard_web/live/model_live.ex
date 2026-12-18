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
  alias LoopyardWeb.Models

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
    models = Models.available(view)
    {agent, effort_now} = Models.for_session(view)

    assign(socket,
      agent: agent,
      models: models,
      model: Models.chosen(models, view.agent.model, view.model_now),
      effort: agent.effort || effort_now
    )
  end

  @impl true
  def handle_event("model", %{"model" => model} = params, socket) do
    Agents.change_setting(socket.assigns.id, params["generation"], :model, model)
    {:noreply, load(socket)}
  end

  def handle_event("effort", %{"effort" => effort} = params, socket) do
    Agents.change_setting(socket.assigns.id, params["generation"], :effort, effort)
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
    <.sheet id="model-sheet" title="Model" close={~p"/agents/#{@id}"}>
      <.menu_group>
        <.menu_choice
          :for={{name, value} <- Models.model_choices(@models, @agent.model)}
          on={value == @model}
          size="text-lead"
          sub={Models.model_out(@agent, name)}
          disabled={
            @agent.inference.draining or (value != @model and Models.model_out(@agent, name) != nil)
          }
          phx-click={
            JS.push("model", value: %{"generation" => @agent.inference.token, "model" => value})
          }
        >
          {name}
        </.menu_choice>
      </.menu_group>
      <.menu_group :if={@agent.inference.efforts != []} label="Effort" class="mt-mid">
        <.menu_choice
          :for={effort <- @agent.inference.efforts}
          on={effort == @effort}
          size="text-lead"
          phx-click={
            JS.push("effort", value: %{"generation" => @agent.inference.token, "effort" => effort})
          }
        >
          {Models.effort_name(effort)}
        </.menu_choice>
      </.menu_group>
    </.sheet>
    """
  end
end
