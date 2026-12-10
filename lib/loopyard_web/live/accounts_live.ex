defmodule LoopyardWeb.AccountsLive do
  @moduledoc """
  The Claude accounts: what each has left, what was spent on it, the agents on
  it; adding one, removing one.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Accounts, Agents, Fleet, SignIn}

  # Changes that arrive close together are read once.
  @settle 250

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Enum.each(Accounts.list(), &Accounts.check_soon(&1.id))
      Accounts.subscribe()
      Agents.subscribe()
      SignIn.subscribe()
    end

    {:ok,
     socket
     |> assign(
       page_title: "Accounts",
       error: nil,
       name: "",
       added: 0,
       due: false
     )
     |> assign(sign_in: SignIn.state())
     |> load()}
  end

  defp load(socket) do
    fleet = Fleet.snapshot()

    assign(socket,
      fleet: fleet,
      due: false
    )
  end

  @impl true
  def handle_event("sign_in", %{"name" => name}, socket) do
    case SignIn.start({:new, name}) do
      :ok -> {:noreply, assign(socket, error: nil, name: name)}
      {:error, text} -> {:noreply, assign(socket, error: text, name: name)}
    end
  end

  def handle_event("sign_in_code", %{"code" => code}, socket) do
    case SignIn.code(code) do
      :ok -> {:noreply, assign(socket, error: nil)}
      {:error, text} -> {:noreply, assign(socket, error: text)}
    end
  end

  def handle_event("sign_in_cancel", _params, socket) do
    SignIn.cancel()
    {:noreply, assign(socket, error: nil)}
  end

  def handle_event("remove", %{"id" => id}, socket) do
    if Enum.any?(Agents.list(), &(&1.account_id == id)) do
      {:noreply,
       put_flash(socket, :error, "Agents still use that account. Move them to another first.")}
    else
      Accounts.remove(id)
      {:noreply, load(socket)}
    end
  end

  @impl true
  def handle_info({:sign_in, %{phase: :done, target: {:account, id}}}, socket) do
    SignIn.cancel()
    name = (Accounts.get(id) || %{name: "the account"}).name

    {:noreply,
     socket
     |> put_flash(:info, "Signed in to #{name}.")
     |> push_navigate(to: ~p"/accounts/#{id}")}
  end

  # A new account signed in: back to the accounts (the app's sheet closes on it).
  def handle_info({:sign_in, %{phase: :done, target: {:new, name}}}, socket) do
    SignIn.cancel()

    {:noreply,
     socket
     |> put_flash(:info, "Signed in to #{name}.")
     |> push_navigate(to: ~p"/accounts")}
  end

  # The sign-in address, the moment Claude gives it: opened at once in the
  # browser (in the app, Safari), so there is no link to find. The button
  # stays for when it did not open.
  def handle_info({:sign_in, %{phase: :awaiting_code, url: url} = state}, socket)
      when is_binary(url) do
    socket =
      if socket.assigns.sign_in.url != url and socket.assigns.live_action == :new,
        do: push_event(socket, "open_url", %{url: url}),
        else: socket

    {:noreply, assign(socket, sign_in: state)}
  end

  def handle_info({:sign_in, state}, socket), do: {:noreply, assign(socket, sign_in: state)}
  def handle_info(:look, socket), do: {:noreply, load(socket)}
  def handle_info(_changed, %{assigns: %{due: true}} = socket), do: {:noreply, socket}

  def handle_info(_changed, socket) do
    Process.send_after(self(), :look, @settle)
    {:noreply, assign(socket, due: true)}
  end

  @impl true
  def render(%{live_action: :new} = assigns) do
    ~H"""
    <.shell
      active={:accounts}
      socket={@socket}
      me={assigns[:me]}
      flash={@flash}
      narrow
      present="sheet"
      title="Add an account"
      back={~p"/accounts"}
      back_label="Accounts"
    >
      <div class="space-y-4 px-3">
        <.alert :if={@error}>{@error}</.alert>
        <form
          :if={@sign_in.phase in [:idle, :failed, :done] or match?({:account, _}, @sign_in.target)}
          id="sign-in-start"
          phx-submit="sign_in"
          class="space-y-4"
        >
          <p class={["text-body", quiet_class()]}>
            You sign in on Claude's site, then paste the code it gives you here.
          </p>
          <.field label="Name">
            <.input
              id={"sign-in-name-#{@added}"}
              name="name"
              value={@name}
              autocomplete="off"
              placeholder="Personal, Work…"
              class="h-12 w-full"
            />
          </.field>
          <.button type="submit" kind={:primary} class="w-full">Sign in with Claude</.button>
        </form>
        <.sign_in_steps :if={match?({:new, _}, @sign_in.target)} state={@sign_in} />
      </div>
    </.shell>
    """
  end

  def render(assigns) do
    ~H"""
    <.shell
      active={:accounts}
      socket={@socket}
      me={assigns[:me]}
      flash={@flash}
      title="Accounts"
      tabs
      add={~p"/accounts/new"}
      add_label="Add an account"
    >
      <:action>
        <%!-- A phone has it as the plus in its bar, and the app in its
        toolbar (`in-toolbar` hides this one there). --%>
        <.link
          navigate={~p"/accounts/new"}
          data-shell="sheet"
          class={[button_class(:primary), "in-toolbar max-md:hidden"]}
        >
          Add an account
        </.link>
      </:action>
      <.empty :if={@fleet.accounts == []} id="accounts-empty" title="No accounts yet">
        Each Claude subscription you add here can run agents. Add one to start; add more and
        an agent can move to another when one runs out for the week.
        <:action>
          <.link navigate={~p"/accounts/new"} data-shell="sheet" class={button_class(:primary)}>
            Add an account
          </.link>
        </:action>
      </.empty>
      <%!-- The whole of it first: what every account together has cost,
      today and over the week, with the week drawn; what is running; how many
      accounts still have room. --%>
      <section
        :if={@fleet.accounts != []}
        id="accounts-total"
        aria-label="Across every account"
        class="mx-3 mb-3 grid gap-x-6 gap-y-4 rounded-lg bg-black/[0.03] px-4 py-4 dark:bg-white/[0.04] sm:grid-cols-[minmax(0,2fr)_minmax(0,1fr)_minmax(0,1fr)]"
      >
        <dl class="grid min-w-0 grid-cols-2 gap-x-6">
          <.figure label="Today" value={money(@fleet.spent.day)} />
          <.figure label="This week" value={money(@fleet.spent.week)} />
          <div :if={@fleet.spent.week > 0} class="col-span-2 pt-2">
            <.spend_bars points={@fleet.trend} />
            <p class={["flex justify-between pt-1 text-meta", quiet_class()]}>
              <span>7 days ago</span><span>Now</span>
            </p>
          </div>
        </dl>
        <dl class="min-w-0">
          <.figure
            label="Agents"
            value={thousands(length(@fleet.agents))}
            note={"#{working(@fleet.agents)} working"}
          />
        </dl>
        <dl class="min-w-0">
          <.figure
            label="Accounts with room"
            value={"#{roomy(@fleet.accounts)} of #{length(@fleet.accounts)}"}
            tone={if roomy(@fleet.accounts) == 0, do: :bad}
          />
        </dl>
      </section>
      <ul class="grid gap-3 px-3 md:grid-cols-2 2xl:grid-cols-3">
        <.account_card
          :for={row <- @fleet.accounts}
          id={"account-" <> row.account.id}
          row={row}
          agents={@fleet.agents}
        />
      </ul>
    </.shell>
    """
  end

  defp working(agents), do: Enum.count(agents, &(&1.status.phase in [:working, :starting]))

  # An account has room when it is neither out nor running low, and its plan
  # was read.
  defp roomy(accounts), do: Enum.count(accounts, &(&1.state == :ok))
end
