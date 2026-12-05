defmodule LoopyardWeb.RailPageLive do
  @moduledoc """
  The left column as a page of its own, for a phone, which has no room for it
  beside a conversation: the places and every agent with what it is doing.
  An agent's back arrow leads here, so going from one agent to another is
  back, then a press. Reached from an agent's name (`/agents/:id/switch`) it
  is the agents alone, with that agent marked: a quick way to another one,
  and a cross that goes back. On a wider screen the column is already beside every
  page; here it stands at its usual width beside a line saying what to do.
  """
  use LoopyardWeb, :live_view

  @impl true
  def mount(params, _session, socket),
    do: {:ok, assign(socket, page_title: "Agents", from: params["id"])}

  @impl true
  def render(assigns) do
    ~H"""
    <div class="flex h-dvh">
      <aside class="flex w-full flex-none flex-col overflow-y-auto overscroll-contain bg-brand-paper-shade safe-area-top md:w-72 dark:bg-brand-ink-raised">
        <div :if={@from} class="flex h-14 flex-none items-center pl-5 pr-2">
          <h1 class="min-w-0 flex-1 truncate text-body font-semibold">Switch agent</h1>
          <.link
            id="close"
            navigate={~p"/agents/#{@from}"}
            aria-label="Close"
            class={[
              "focus-ring inline-flex h-11 w-11 flex-none items-center justify-center rounded-lg",
              hover_class()
            ]}
          >
            <svg
              class="h-6 w-6"
              viewBox="0 0 24 24"
              fill="none"
              stroke="currentColor"
              stroke-width="1.7"
              stroke-linecap="round"
              aria-hidden="true"
            >
              <path d="M6 6l12 12M18 6 6 18" />
            </svg>
          </.link>
        </div>
        {live_render(@socket, LoopyardWeb.RailLive,
          id: "rail",
          container: {:div, class: "flex min-h-full flex-col"},
          session: %{
            "active" => nil,
            "current" => @from,
            "me" => assigns[:me],
            "only" => @from && "agents"
          }
        )}
      </aside>
      <main class="hidden min-w-0 flex-1 items-center justify-center md:flex">
        <.note>Choose an agent on the left.</.note>
      </main>
    </div>
    """
  end
end
