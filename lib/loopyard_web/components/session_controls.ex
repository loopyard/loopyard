defmodule LoopyardWeb.SessionControls do
  @moduledoc """
  One set of session controls for the browser popover, the app sheet and
  agent settings. Only the expanded field needs rows in the document.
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

    {:ok, assign(socket, Map.put_new(assigns, :picker, false))}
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
    <div id={@id} class="min-w-0">
      <%= if @picker do %>
        <p
          data-picker-caption
          class={[
            "mt-minor border-t border-black/10 px-mid pb-minor pt-near text-meta font-medium dark:border-white/10",
            quiet_class()
          ]}
        >
          This session
        </p>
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
        <.menu_group label="This session">
          <div :for={field <- @session.controls}>
            <button
              type="button"
              class={[
                "focus-ring flex min-h-11 w-full items-center justify-between gap-near rounded-md px-mid py-minor text-left",
                @size
              ]}
              phx-target={@myself}
              phx-click="expand"
              phx-value-key={field.key}
              aria-expanded={to_string(field.key == @expanded)}
            >
              {field.label}
              <span class={["min-w-0 truncate", quiet_class()]}>
                {selection(@session, field)}
                <span aria-hidden="true">{if field.key == @expanded, do: "⌃", else: "⌄"}</span>
              </span>
            </button>
            <.options
              :if={field.key == @expanded}
              field={field}
              session={@session}
              size={@size}
              myself={@myself}
            />
          </div>
        </.menu_group>
      <% end %>
      <p :if={@error} role="alert" class={["px-mid py-near text-meta", tone_class(:bad)]}>{@error}</p>
    </div>
    """
  end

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
