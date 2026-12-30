defmodule LoopyardWeb.AccountsLive do
  @moduledoc "Inference usage and provider selection. Each provider owns its sign-in page."
  use LoopyardWeb, :live_view

  import LoopyardWeb.UI.Home, only: [account_rows: 1, inference_week: 1, provider_mark: 1]

  alias Loopyard.{Accounts, Agents, Fleet, People}

  # Changes that arrive close together are read once.
  @settle 250

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Enum.each(Accounts.list(), &Accounts.check_soon(&1.id))
      Accounts.subscribe()
      Agents.subscribe()
    end

    {:ok, socket |> assign(page_title: title(socket.assigns.live_action), due: false) |> load()}
  end

  @impl true
  def handle_params(_params, _uri, socket),
    do: {:noreply, assign(socket, page_title: title(socket.assigns.live_action))}

  # The page's title is what its heading says.
  defp title(:new), do: if(setting_up?(), do: "Connect an account", else: "Add an account")
  defp title(_), do: "Inference"

  defp load(socket), do: assign(socket, fleet: Fleet.snapshot(), due: false)

  @impl true
  def handle_event("remove", %{"id" => id}, socket) do
    cond do
      not People.owner?(socket.assigns.person) ->
        {:noreply, socket}

      Enum.any?(Agents.list(), &(&1.account_id == id)) ->
        {:noreply,
         put_flash(socket, :error, "Agents still use that account. Move them to another first.")}

      true ->
        Accounts.remove(id)
        {:noreply, load(socket)}
    end
  end

  @impl true
  def handle_info(:look, socket), do: {:noreply, load(socket)}
  def handle_info(_changed, %{assigns: %{due: true}} = socket), do: {:noreply, socket}

  def handle_info(_changed, socket) do
    Process.send_after(self(), :look, @settle)
    {:noreply, assign(socket, due: true)}
  end

  defp setting_up?, do: Loopyard.Agents.list() == []

  @impl true
  def render(%{live_action: :new} = assigns) do
    assigns = assign(assigns, demo: Loopyard.Demo.open?())

    ~H"""
    <.shell
      panes={assigns[:panes] == true}
      active={:accounts}
      socket={@socket}
      me={assigns[:person]}
      flash={@flash}
      narrow
      centered={setting_up?()}
      title={title(:new)}
      back={!setting_up?() && ~p"/inference"}
      back_label="Inference"
    >
      <LoopyardWeb.JoinHTML.setup show={setting_up?() and Loopyard.Accounts.list() == []} at={3}>
        <div class="space-y-mid px-mid">
          <.note :if={@demo} id="demo-accounts">
            This is a demo, and its accounts are made up. On your own Loopyard, you sign in here with the account your agents run on.
          </.note>
          <.note :if={!@demo}>
            Choose a provider. You can add more accounts later.
          </.note>
          <.rows :if={!@demo} id="providers">
            <.row
              :for={provider <- Loopyard.Inference.Providers.interactive()}
              id={"provider-#{provider.kind}"}
              navigate={provider.sign_in.path}
              data-shell="push"
              chevron
            >
              <:icon><.provider_mark icon={provider[:icon]} /></:icon>
              <span class="min-w-0 grow">
                <span class="block font-semibold">{provider.name}</span>
                <span class={["block text-meta", quiet_class()]}>
                  {provider.maker} · {provider.sign_in.plan}
                </span>
              </span>
            </.row>
          </.rows>
        </div>
      </LoopyardWeb.JoinHTML.setup>
    </.shell>
    """
  end

  def render(assigns) do
    ~H"""
    <.shell
      panes={assigns[:panes] == true}
      active={:accounts}
      socket={@socket}
      me={assigns[:person]}
      flash={@flash}
      title="Inference"
      tabs
      add={~p"/accounts/new"}
      add_label="Add an account"
    >
      <.empty :if={@fleet.accounts == []} id="accounts-empty" title="No accounts yet">
        Add an account to start an agent.
        <:action>
          <.link navigate={~p"/accounts/new"} data-shell="push" class={button_class(:primary)}>
            Add an account
          </.link>
        </:action>
      </.empty>
      <div :if={@fleet.accounts != []} class="max-w-5xl">
        <.inference_week fleet={@fleet} />
        <.account_rows fleet={@fleet} />
      </div>
    </.shell>
    """
  end
end
