defmodule LoopyardWeb.SessionControls do
  @moduledoc """
  One set of session controls: in the model's popover and sheet (`picker`),
  where only the expanded field has rows in the document, and in the
  agent's column, where each is a row that opens its menu, as Model and
  Effort are.
  """
  use Phoenix.LiveComponent
  import LoopyardWeb.UI.Look
  import LoopyardWeb.UI.Panel
  alias Loopyard.Agents

  @impl true
  def update(assigns, socket) do
    socket =
      if socket.assigns[:session] && socket.assigns.session.token == assigns.session.token,
        do: socket,
        else: assign(socket, expanded: nil, error: nil)

    {:ok,
     assign(socket, assigns |> Map.put_new(:picker, false) |> Map.put_new(:size, "text-body"))}
  end

  @impl true
  def handle_event("expand", %{"key" => key}, socket) do
    {:noreply, assign(socket, expanded: if(socket.assigns.expanded != key, do: key), error: nil)}
  end

  def handle_event("choose", %{"generation" => token, "key" => key, "choice" => value}, socket) do
    case Agents.change_control(socket.assigns.agent_id, token, key, value) do
      :ok -> {:noreply, assign(socket, error: nil, expanded: nil)}
      {:error, text} -> {:noreply, assign(socket, error: text)}
    end
  end

  defp selection(%{pending: key, diagnostics: %{delayed: true}}, %{key: key}),
    do: "Unconfirmed"

  defp selection(%{pending: key}, %{key: key}), do: "Applying…"
  defp selection(_, field), do: field.name

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id} class="min-w-0" data-picker-group={@picker}>
      <%= if @picker do %>
        <.picker_field
          :for={field <- @session.controls}
          id={@id <> "-" <> field.key}
          label={field.label}
          value={selection(@session, field)}
          open={field.key == @expanded}
          phx-target={@myself}
          phx-click="expand"
          phx-value-key={field.key}
        >
          <.options
            :if={field.key == @expanded}
            field={field}
            session={@session}
            size={@size}
            myself={@myself}
          />
        </.picker_field>
      <% else %>
        <.panel_group id={@id <> "-group"} label="This session" class="!pt-apart">
          <%= for field <- @session.controls do %>
            <.panel_fact label={field.label} popover={@id <> "-" <> field.key <> "-pop"}>
              {selection(@session, field)}
            </.panel_fact>
          <% end %>
        </.panel_group>
        <.panel_popover
          :for={field <- @session.controls}
          id={@id <> "-" <> field.key <> "-pop"}
          role="menu"
        >
          <.options
            field={field}
            session={@session}
            size={@size}
            myself={@myself}
            popover={@id <> "-" <> field.key <> "-pop"}
          />
        </.panel_popover>
      <% end %>
      <p :if={@error} role="alert" class={["px-mid py-near text-meta", tone_class(:bad)]}>{@error}</p>
    </div>
    """
  end

  attr :field, :map, required: true
  attr :session, :map, required: true
  attr :size, :string, required: true
  attr :myself, :any, required: true
  attr :popover, :string, default: nil, doc: "the menu a choice closes"

  defp options(assigns) do
    ~H"""
    <div role="menu" aria-label={@field.label}>
      <.menu_choice
        :for={choice <- @field.choices}
        size={@size}
        on={@field.value == choice.value}
        disabled={!@session.ready or @field.value == choice.value}
        phx-click="choose"
        phx-target={@myself}
        phx-value-generation={@session.token}
        phx-value-key={@field.key}
        phx-value-choice={choice.value}
        data-confirm={choice.confirm}
        popovertarget={@popover}
        popovertargetaction={@popover && "hide"}
      >
        {choice.name}
      </.menu_choice>
      <p class={["px-mid pb-near text-meta", quiet_class()]}>
        {Enum.find(@field.choices, &(&1.value == @field.value)).hint}
        <span :if={!@session.ready}>Changes are available when the agent is ready.</span>
      </p>
    </div>
    """
  end
end
