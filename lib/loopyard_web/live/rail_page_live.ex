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
    <div class="page-shade flex h-page">
      <.shell_tabs :if={!@from} active="agents" />
      <aside class="flex w-full flex-none flex-col overflow-y-auto overscroll-contain bg-brand-paper-shade pb-bar safe-area-top md:w-72 dark:bg-brand-ink-raised">
        <.sheet_head :if={@from} title="Switch agent" close={~p"/agents/#{@from}"} />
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
