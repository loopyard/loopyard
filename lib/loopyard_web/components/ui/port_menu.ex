defmodule LoopyardWeb.UI.PortMenu do
  @moduledoc """
  What a person can do with a port, the same menu wherever one is listed:
  the Ports page and the machine view beside an agent.
  """
  use Phoenix.Component
  use LoopyardWeb, :verified_routes

  import LoopyardWeb.UI, only: [browser_links: 5, public_left: 1]
  import LoopyardWeb.UI.Display, only: [line_icon: 1]
  import LoopyardWeb.UI.Look
  import LoopyardWeb.UI.Panel, only: [panel_popover: 1, menu_group: 1, menu_item: 1]

  attr :id, :string, required: true
  attr :port, :map, required: true
  attr :host, :string, required: true
  attr :person, :any, default: nil
  attr :tick, :any, default: nil

  @doc """
  A port's ways in, in a menu hung from its row: here (the app's own
  browser window), a browser of the person's own, or a link to copy; its
  address over them, and what a copied link does under them. A port that
  cannot be reached from here has only its own page.
  """
  def port_menu(assigns) do
    host = assigns.host
    listen = assigns.port.listen

    assigns =
      assign(assigns,
        at: Loopyard.Ports.reach(host, listen),
        here: Loopyard.Ports.open_link(host, listen, assigns.person, assigns.tick),
        links:
          if(assigns.person,
            do:
              browser_links(
                host,
                listen,
                assigns.person,
                assigns.tick,
                assigns.port[:public_until]
              ),
            else: %{open: nil, copy: nil, cert: nil}
          )
      )

    ~H"""
    <.panel_popover id={@id} role="menu">
      <.menu_group label={(@at && URI.parse(@at).authority) || "Port #{@port.port}"} keep_label>
        <.menu_item
          :if={@at}
          id={@id <> "-here"}
          href={@here || @at <> "/"}
          target="_blank"
          rel="noopener"
          popovertarget={@id}
          popovertargetaction="hide"
        >
          <:icon><.line_icon name={:window} class="size-4" weight="2" /></:icon>
          Open
        </.menu_item>
        <.menu_item
          :if={@links.open}
          id={@id <> "-browser"}
          href={@links.open}
          target="_blank"
          rel="noopener noreferrer"
          data-shell="external"
          popovertarget={@id}
          popovertargetaction="hide"
        >
          <:icon><.line_icon name={:browser} class="size-4" weight="2" /></:icon>
          Open in browser
        </.menu_item>
        <.menu_item :if={@links.copy} id={@id <> "-copy"} phx-hook="Copy" data-text={@links.copy}>
          <:icon><.line_icon name={:copy} class="size-4" weight="2" /></:icon>
          Copy link
        </.menu_item>
        <%!-- Its own page: who serves it, what it leads to, sharing it. --%>
        <.menu_item
          id={@id <> "-page"}
          href={~p"/ports/#{@port.listen}"}
          data-phx-link="redirect"
          data-phx-link-state="push"
          data-shell="push"
        >
          <:icon><.line_icon name={:plug} class="size-4" weight="2" /></:icon>
          About this port
        </.menu_item>
      </.menu_group>
      <p
        :if={@links.copy && !@port[:public_until]}
        class={["px-mid pb-near pt-minor text-meta", quiet_class()]}
      >
        A copied link opens it once, in any browser, for a few minutes.
      </p>
      <p :if={@port[:public_until]} class={["px-mid pb-near pt-minor text-meta", tone_class(:live)]}>
        Anyone with the link can open it, for {public_left(@port.public_until)} more.
      </p>
      <p :if={@links.cert == :own_key} class={["px-mid pb-near text-meta", quiet_class()]}>
        Your browser will warn about this address: its certificate is this server's own.
      </p>
    </.panel_popover>
    """
  end
end
