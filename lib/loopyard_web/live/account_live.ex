defmodule LoopyardWeb.AccountLive do
  @moduledoc """
  One account, Claude or Codex: how full it is and what was spent on it.
  Further in, its agents (`FleetLive`) and its settings: its name, signing
  it in again, removing it.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Accounts, Agents, Fleet, Machines, People, Inference.Providers}

  # Changes that arrive close together are read once.
  @settle 250

  @impl true
  def mount(%{"id" => id} = params, _session, socket) do
    case Loopyard.id?(id) && Accounts.get(id) do
      %{} = account ->
        inline = Providers.inline_sign_in(account)
        owner? = People.owner?(socket.assigns.person)

        if connected?(socket) do
          Accounts.subscribe()
          Agents.subscribe()
          Machines.subscribe()
          if inline, do: inline.subscribe()
          Accounts.check_soon(id)
          # Come to sign in again (`Providers.reconnect_path/2`): it is begun.
          if owner? && inline && params["sign_in"] == "now" &&
               Application.get_env(:loopyard, :sign_in_on_open, true) &&
               not mine?(inline.state(), id),
             do: inline.start({:account, id})
        end

        {:ok,
         socket
         |> assign(
           id: id,
           owner?: owner?,
           agent: LoopyardWeb.Reconnect.agent(params),
           editing: nil,
           removing: false,
           inline: inline,
           sign_in: inline && inline.state(),
           due: false
         )
         |> load()}

      _ ->
        {:ok, push_navigate(socket, to: ~p"/inference")}
    end
  end

  defp load(socket) do
    case Accounts.get(socket.assigns.id) do
      nil ->
        push_navigate(socket, to: ~p"/inference")

      account ->
        fleet = Fleet.snapshot()

        assign(socket,
          account: account,
          provider: Providers.for_account(account),
          page_title: account.name,
          fleet: fleet,
          row: Enum.find(fleet.accounts, &(&1.account.id == account.id)),
          agents: Enum.filter(fleet.agents, &(&1.agent.account_id == account.id)),
          due: false
        )
    end
  end

  # Its sign-in, and whether it is here at all, are an owner's
  # (`LoopyardWeb.OwnerOnly`).
  @impl true
  def handle_event(event, _params, %{assigns: %{owner?: false}} = socket)
      when event in ~w(sign_in sign_in_code sign_in_cancel remove),
      do: {:noreply, socket}

  def handle_event("edit", %{"row" => row}, socket),
    do: {:noreply, update(socket, :editing, &if(&1 == row, do: nil, else: row))}

  def handle_event("rename", %{"name" => name}, socket) do
    case Accounts.rename(socket.assigns.id, name) do
      {:ok, _account} -> {:noreply, socket |> assign(editing: nil) |> load()}
      _ -> {:noreply, put_flash(socket, :error, "Give the account a name.")}
    end
  end

  def handle_event("note", %{"login" => login}, socket) do
    Accounts.note(socket.assigns.id, login)
    {:noreply, socket |> assign(editing: nil) |> load()}
  end

  def handle_event("sign_in", _, %{assigns: %{provider: %{sign_in: %{renew: path}}}} = socket)
      when is_binary(path) do
    {:noreply, push_navigate(socket, to: "/accounts/#{socket.assigns.id}/#{path}")}
  end

  def handle_event(event, _, %{assigns: %{inline: nil}} = socket)
      when event in ["sign_in", "sign_in_code", "sign_in_cancel"], do: {:noreply, socket}

  def handle_event("sign_in", _params, socket) do
    case socket.assigns.inline.start({:account, socket.assigns.id}) do
      :ok -> {:noreply, socket}
      {:error, text} -> {:noreply, put_flash(socket, :error, text)}
    end
  end

  def handle_event("sign_in_code", %{"code" => code}, socket) do
    case socket.assigns.inline.code({:account, socket.assigns.id}, code) do
      :ok -> {:noreply, clear_flash(socket)}
      {:error, text} -> {:noreply, put_flash(socket, :error, text)}
    end
  end

  def handle_event("sign_in_cancel", _params, socket) do
    socket.assigns.inline.cancel({:account, socket.assigns.id})
    {:noreply, socket}
  end

  # Asked twice, in the page: the app shows no browser confirm.
  def handle_event("remove", _params, %{assigns: %{removing: false}} = socket)
      when socket.assigns.agents == [],
      do: {:noreply, assign(socket, removing: true)}

  def handle_event("remove", _params, socket) do
    if socket.assigns.agents != [] do
      {:noreply,
       put_flash(socket, :error, "Agents still use this account. Move them to another first.")}
    else
      Accounts.remove(socket.assigns.id)
      {:noreply, push_navigate(socket, to: ~p"/inference")}
    end
  end

  @impl true
  def handle_info(
        {:sign_in, %{phase: :done, target: {:account, id}}},
        %{assigns: %{id: id}} = socket
      ) do
    socket.assigns.inline.cancel({:account, socket.assigns.id})

    socket = put_flash(socket, :info, LoopyardWeb.Reconnect.done())

    if socket.assigns.agent,
      do:
        {:noreply,
         push_navigate(socket, to: LoopyardWeb.Reconnect.back(socket.assigns.agent, id))},
      else: {:noreply, assign(socket, sign_in: socket.assigns.inline.state())}
  end

  def handle_info({:sign_in, state}, socket), do: {:noreply, assign(socket, sign_in: state)}

  def handle_info(:look, socket), do: {:noreply, load(socket)}
  def handle_info(_changed, %{assigns: %{due: true}} = socket), do: {:noreply, socket}

  def handle_info(_changed, socket) do
    Process.send_after(self(), :look, @settle)
    {:noreply, assign(socket, due: true)}
  end

  defp mine?(%{target: {:account, id}}, id), do: true
  defp mine?(_state, _id), do: false

  defp signed(%{signed_at: at}) when is_integer(at), do: "Signed in " <> ago(at)
  defp signed(%{created_at: at}) when is_integer(at), do: "Added " <> ago(at)
  defp signed(_account), do: "Signed in"

  @impl true
  def render(%{live_action: :settings} = assigns) do
    ~H"""
    <.shell
      panes={assigns[:panes] == true}
      active={:accounts}
      socket={@socket}
      me={assigns[:person]}
      flash={@flash}
      title={"Settings for " <> @account.name}
      back={~p"/accounts/#{@id}"}
      back_label={@account.name}
    >
      <.signing_in {signing(assigns)} />
      <div class="max-w-2xl space-y-major">
        <div class={box_class()}>
          <.setting row="name" label="Name" value={@account.name} editing={@editing}>
            <form id="rename-account" phx-submit="rename" class="flex gap-near">
              <.input name="name" value={@account.name} aria-label="Name" autocomplete="off" />
              <.button type="submit" kind={:primary}>Save</.button>
            </form>
          </.setting>
          <.setting
            row="login"
            label={Accounts.agent_name(@account) <> " login"}
            value={@account.login || "Not noted"}
            editing={@editing}
          >
            <.note :if={@provider.sign_in && @provider.sign_in.login_hint} small class="pb-near">
              {@provider.sign_in.login_hint}
            </.note>
            <form id="note-account" phx-submit="note" class="flex gap-near">
              <.input
                name="login"
                value={@account.login}
                aria-label={@provider.name <> " login"}
                autocomplete="off"
                placeholder="you@example.com"
              />
              <.button type="submit" kind={:primary}>Save</.button>
            </form>
          </.setting>
          <.setting
            :if={@owner? && @provider.sign_in}
            row="sign_in"
            label="Sign-in"
            value={signed(@account)}
            editing={@editing}
          >
            <.note small class="pb-mid">{@provider.sign_in.hint}</.note>
            <.button
              :if={@inline && !mine?(@sign_in, @id)}
              phx-click="sign_in"
            >
              Sign in again
            </.button>
            <.link
              :if={is_binary(@provider.sign_in.renew)}
              id={"#{@provider.kind}-sign-in-again"}
              navigate={"/accounts/#{@id}/#{@provider.sign_in.renew}"}
              data-shell="push"
              class={button_class()}
            >
              Sign in again
            </.link>
          </.setting>
        </div>
        <.button
          :if={@owner?}
          kind={:danger}
          class="mx-mid"
          phx-click="remove"
        >
          {if @removing,
            do: "Press again to remove #{@account.name} and delete its token",
            else: "Remove account"}
        </.button>
      </div>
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
      title={@account.name}
      back={~p"/inference"}
      back_label="Inference"
    >
      <:sub>
        <%!-- One line: a long login ends in an ellipsis, and is whole under This account. --%>
        <.note class="truncate pt-minor">
          <% block = account_block(@account) %>
          {[block && elem(block, 0), Accounts.agent_name(@account), @account.login, signed(@account)]
          |> Enum.reject(&is_nil/1)
          |> Enum.join(" · ")}
        </.note>
        <p :if={Accounts.credit?(@account)} class="pt-near text-body">
          Its plan is used up until it resets. It can still run on credit, which is billed.
        </p>
      </:sub>

      <.signing_in {signing(assigns)} />

      <.section label="Inference">
        <.note :if={Accounts.windows(@account) == []} quiet class="px-mid pb-mid">
          No plan limits reported yet.
        </.note>
        <%!-- Every reported limit, each as a line and a calm bar. --%>
        <div
          :if={Accounts.windows(@account) != []}
          id="account-limits"
          class="max-w-xl space-y-mid px-mid pb-major"
        >
          <.meter :for={window <- windows_in_order(Accounts.windows(@account))} window={window} />
        </div>
        <.figures id="account-figures">
          <.annunciator :if={@row} label="API estimate, 24 h">
            {count(@row.spent.tokens_day)} tokens
            <:note>{api_cost(@row.spent, :day) || "No estimate"}</:note>
            <:foot><span class="text-meta">7 days · {spent_text(@row, :week)}</span></:foot>
          </.annunciator>
          <.annunciator :if={@row} label="Agents working" tone={@row.working > 0 && :live}>
            {@row.working} of {@row.agents}
          </.annunciator>
        </.figures>
      </.section>

      <.rows id="account-parts" class="mt-major max-w-2xl">
        <.part_row
          id="to-agents"
          to={~p"/accounts/#{@id}/agents"}
          icon={:agent}
          label="Agents"
          figure={agents_words(@agents)}
        />
        <.part_row
          id="to-settings"
          to={~p"/accounts/#{@id}/settings"}
          icon={:gear}
          label="Settings"
          figure="Name, sign-in"
        />
      </.rows>
    </.shell>
    """
  end

  defp signing(assigns), do: Map.take(assigns, [:id, :account, :provider, :sign_in, :owner?])

  attr :id, :string, required: true
  attr :account, :map, required: true
  attr :provider, :map, required: true
  attr :sign_in, :any, required: true
  attr :owner?, :boolean, required: true

  # What keeps the account from running agents, and signing it in again as
  # it goes: on both its pages, since either can start it.
  defp signing_in(assigns) do
    ~H"""
    <div
      :if={Accounts.refused?(@account) or Accounts.ending?(@account) or mine?(@sign_in, @id)}
      id="account-sign-in"
      class="space-y-mid px-mid pb-major"
    >
      <div
        :if={Accounts.refused?(@account) and not mine?(@sign_in, @id)}
        class="space-y-mid rounded-xl bg-brand-rose/10 p-mid"
      >
        <p class="text-body font-semibold text-brand-rose dark:text-brand-rose-bright">
          This account can't run agents
        </p>
        <p class="text-body">{@account.check["error"]}</p>
        <.button :if={@owner? && @provider.sign_in} kind={:primary} phx-click="sign_in" class="w-full">Sign in again</.button>
        <p :if={!@owner?} class="text-body">An owner can sign it in again.</p>
      </div>
      <.note
        :if={Accounts.ending?(@account) and not mine?(@sign_in, @id)}
        class={tone_class(:warn)}
      >
        {@account.check["error"]}
      </.note>
      <.sign_in_steps :if={@owner? && mine?(@sign_in, @id)} state={@sign_in} />
    </div>
    """
  end
end
