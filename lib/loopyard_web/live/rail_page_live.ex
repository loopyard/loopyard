defmodule LoopyardWeb.RailPageLive do
  @moduledoc """
  The agents, as a page of their own: the switcher an agent's name opens.
  It is the left column as it stands beside an agent (the mark that leads
  home, a new agent, every agent with what it is doing), at one address for
  every agent, so the native app keeps one copy of it loaded and shows it
  at once under the name (Hyperkit's `data-shell-warm`). That is also why
  it marks no agent as the one you came from: nothing in its address says
  which. On a wider screen the column is already beside every page; here it
  stands at its usual width beside a line saying what to do.
  """
  use LoopyardWeb, :live_view

  @impl true
  def mount(_params, _session, socket), do: {:ok, assign(socket, page_title: "Agents")}

  @impl true
  def render(assigns) do
    ~H"""
    <%!-- In the app a popover under the agent's name: an agent chosen in it
    is where the popover lands, loaded in place of the one beneath. --%>
    <div class="page-shade flex h-page" data-shell-present="popover">
      <aside class="flex w-full flex-none flex-col overflow-y-auto overscroll-contain bg-brand-paper-shade pb-bar safe-area-top md:w-72 dark:bg-brand-ink-raised">
        {live_render(@socket, LoopyardWeb.RailLive,
          id: "rail",
          container: {:div, class: "flex min-h-full flex-col"},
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
