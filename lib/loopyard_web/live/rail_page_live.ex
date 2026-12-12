defmodule LoopyardWeb.RailPageLive do
  @moduledoc """
  The agents, as a page of their own: where a phone goes to pick another.
  It is the left column as it stands beside an agent (the mark that leads
  home, a new agent, the settings, every agent with what it is doing). In
  the native app on a phone it is the screen to the left of whatever is
  open, pulled in from the left edge (`UI.drawer_tab`): one address for
  every agent, so it marks none as the one you came from. On a wider screen
  the column is already beside every page; here it stands at its usual
  width beside a line saying what to do.
  """
  use LoopyardWeb, :live_view

  @impl true
  def mount(_params, _session, socket), do: {:ok, assign(socket, page_title: "Agents")}

  @impl true
  def render(assigns) do
    ~H"""
    <div class="page-shade flex h-page">
      <aside class="flex w-full flex-none flex-col overflow-y-auto overscroll-contain bg-brand-paper-shade safe-area-top md:w-72 dark:bg-brand-ink-raised">
        {live_render(@socket, LoopyardWeb.RailLive,
          id: "rail",
          container: {:div, class: "flex min-h-[calc(100%_+_1px)] flex-none flex-col pb-end"},
          session: %{"active" => nil, "current" => nil, "me" => assigns[:me], "switcher" => true}
        )}
      </aside>
      <main class="hidden min-w-0 flex-1 items-center justify-center md:flex">
        <.note>Choose an agent on the left.</.note>
      </main>
    </div>
    """
  end
end
