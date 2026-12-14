defmodule LoopyardWeb.AccountsLive do
  @moduledoc """
  The Claude accounts: what each has left, what was spent on it, the agents on
  it; adding one, removing one.
  """
  use LoopyardWeb, :live_view

  import LoopyardWeb.UI.Home, only: [account_rows: 1, week_ahead: 1]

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
       page_title: title(socket.assigns.live_action),
       error: nil,
       name: "",
       added: 0,
       due: false
     )
     |> assign(sign_in: SignIn.state())
     |> load()
     |> ready()}
  end

  @impl true
  def handle_params(_params, _uri, socket),
    do: {:noreply, assign(socket, page_title: title(socket.assigns.live_action))}

  # The page's title is what its heading says.
  defp title(:new),
    do: if(setting_up?(), do: "Connect your Claude account", else: "Add an account")

  defp title(_), do: "Accounts"

  # Opening the page to add an account gets the sign-in ready at once, so
  # the first thing pressed is the link to Claude itself and not a button
  # that then shows another button. Left alone when one is already under way.
  defp ready(%{assigns: %{live_action: :new, sign_in: %{phase: phase}}} = socket)
       when phase in [:idle, :failed, :done] do
    if connected?(socket) and Application.get_env(:loopyard, :sign_in_on_open, true) do
      SignIn.start({:new, ""})
      assign(socket, sign_in: SignIn.state())
    else
      socket
    end
  end

  defp ready(socket), do: socket

  defp load(socket) do
    fleet = Fleet.snapshot()

    assign(socket,
      fleet: fleet,
      due: false
    )
  end

  @impl true
  def handle_event("sign_in", _params, socket) do
    case SignIn.start({:new, ""}) do
      :ok -> {:noreply, assign(socket, error: nil)}
      {:error, text} -> {:noreply, assign(socket, error: text)}
    end
  end

  # The one box takes either thing Claude gives: the code its sign-in page
  # shows, or a whole token from `claude setup-token` run in a terminal.
  def handle_event("sign_in_code", %{"code" => "sk-ant-" <> _ = token}, socket) do
    case Accounts.add("", token) do
      {:ok, account} ->
        SignIn.cancel()
        # Proved at once: the token is tried and what the account has left read.
        Accounts.check_soon(account.id, true)

        {:noreply,
         socket
         |> put_flash(:info, "Added #{account.name}.")
         |> push_navigate(to: after_adding(~p"/accounts/#{account.id}"))}

      {:error, text} ->
        {:noreply, assign(socket, error: text)}
    end
  end

  def handle_event("sign_in_code", %{"code" => code}, socket) do
    case SignIn.code(String.trim(code)) do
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
     |> push_navigate(to: after_adding(~p"/accounts/#{id}"))}
  end

  # A new account signed in: back to the accounts (the app's sheet closes on it).
  def handle_info({:sign_in, %{phase: :done, target: {:new, name}}}, socket) do
    SignIn.cancel()

    {:noreply,
     socket
     |> put_flash(:info, "Signed in to #{name}.")
     |> push_navigate(to: after_adding(~p"/accounts"))}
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

  # While this Loopyard is still new (no agent has ever been made), adding
  # an account is a step of setting it up, and the next is the first agent.
  defp after_adding(otherwise), do: if(setting_up?(), do: ~p"/agents/new", else: otherwise)
  defp setting_up?, do: Loopyard.Agents.list() == []

  @impl true
  def render(%{live_action: :new} = assigns) do
    # A sign-in for a new account, as against one renewing an account on
    # its own page, which this page leaves alone.
    assigns = assign(assigns, new?: match?({:new, _}, assigns.sign_in.target))

    ~H"""
    <.shell
      panes={assigns[:panes] == true}
      active={:accounts}
      socket={@socket}
      me={assigns[:person]}
      flash={@flash}
      narrow
      centered={setting_up?()}
      title={if setting_up?(), do: "Connect your Claude account", else: "Add an account"}
      back={!setting_up?() && ~p"/accounts"}
      back_label="Accounts"
    >
      <LoopyardWeb.JoinHTML.setup show={setting_up?() and Loopyard.Accounts.list() == []} at={3}>
        <div class="space-y-mid px-mid">
          <.note>
            Loopyard runs agents on your Claude subscription. Connecting it takes a minute and three steps:
          </.note>
          <div id="sign-in" class="space-y-major pt-near">
            <.step
              n={1}
              label="Sign in with Claude"
              hint="Claude opens in a new tab. Sign in there and press Authorize."
            >
              <a
                :if={@new? and @sign_in.phase == :awaiting_code}
                id="sign-in-open"
                href={@sign_in.url}
                target="_blank"
                rel="noopener"
                data-shell="external"
                class={button_class(:primary)}
              >
                Sign in with Claude ↗
              </a>
              <.button :if={@new? and @sign_in.phase == :starting} kind={:primary} disabled>
                Getting the sign-in ready…
              </.button>
              <.button :if={@new? and @sign_in.phase == :exchanging} disabled>Signed in with Claude</.button>
              <form
                :if={!@new? or @sign_in.phase in [:idle, :failed, :done]}
                id="sign-in-start"
                phx-submit="sign_in"
              >
                <.alert :if={@new? and @sign_in.phase == :failed} class="mb-mid">
                  {@sign_in.error}
                </.alert>
                <.button type="submit" kind={:primary}>
                  {if @new? and @sign_in.phase == :failed,
                    do: "Try again",
                    else: "Sign in with Claude"}
                </.button>
              </form>
            </.step>
            <.step
              n={2}
              label="Copy the code Claude gives you"
              hint="At the end Claude shows a long code with a # in the middle, and says to paste it into Claude Code. Copy all of it and come back to this tab."
            >
            </.step>
            <.step
              n={3}
              label="Paste the code here"
              hint="That connects the account. Loopyard keeps it on this machine."
            >
              <.alert
                :if={@new? and @sign_in.phase == :awaiting_code and @sign_in.error}
                class="mb-mid"
              >
                {@sign_in.error}
              </.alert>
              <form id="sign-in-code" phx-submit="sign_in_code" class="flex gap-near">
                <.input
                  name="code"
                  literal
                  aria-label="Code from Claude"
                  placeholder="Code from Claude"
                  autocomplete="off"
                  autocapitalize="off"
                  spellcheck="false"
                />
                <.button
                  type="submit"
                  kind={:primary}
                  disabled={@new? and @sign_in.phase == :exchanging}
                  phx-disable-with="Connecting…"
                >
                  {if @new? and @sign_in.phase == :exchanging, do: "Connecting…", else: "Connect"}
                </.button>
              </form>
              <%!-- What is happening to the code, said where it was pasted. --%>
              <div
                :if={@new? and @sign_in.phase == :exchanging}
                id="sign-in-connecting"
                role="status"
                class={["mt-mid rounded-lg p-mid", inset_class()]}
              >
                <p class="text-body font-semibold">Connecting to Claude…</p>
                <p class={["pt-minor text-meta", quiet_class()]}>
                  Claude is checking your code. This takes a few seconds, and the page goes on by itself.
                </p>
              </div>
              <.alert :if={@error} class="mt-mid">{@error}</.alert>
              <.note small quiet class="pt-near">
                If Claude ends on a page that will not open instead of a code, paste that page's address. A token from
                <code class="literal">claude setup-token</code>
                works here too.
              </.note>
            </.step>
          </div>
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
          data-shell="push"
          class={[button_class(:primary), "in-toolbar max-md:hidden"]}
        >
          Add an account
        </.link>
      </:action>
      <.empty :if={@fleet.accounts == []} id="accounts-empty" title="No accounts yet">
        Each Claude subscription you add here can run agents. Add one to start; add more and
        an agent can move to another when one runs out for the week.
        <:action>
          <.link navigate={~p"/accounts/new"} data-shell="push" class={button_class(:primary)}>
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
        class="mx-mid mb-mid grid gap-x-major gap-y-mid rounded-lg bg-black/[0.03] px-mid py-mid dark:bg-white/[0.04] sm:grid-cols-[minmax(0,2fr)_minmax(0,1fr)_minmax(0,1fr)]"
      >
        <dl class="grid min-w-0 grid-cols-2 gap-x-major">
          <.figure label="Today" value={money(@fleet.spent.day)} />
          <.figure label="This week" value={money(@fleet.spent.week)} />
          <div :if={@fleet.spent.week > 0} class="col-span-2 pt-near">
            <.spend_bars points={@fleet.trend} />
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
      <.week_ahead :if={@fleet.accounts != []} fleet={@fleet} />
      <.account_rows :if={@fleet.accounts != []} fleet={@fleet} />
    </.shell>
    """
  end

  defp working(agents), do: Enum.count(agents, &(&1.status.phase in [:working, :starting]))

  # An account has room when it is neither out nor running low, and its plan
  # was read.
  defp roomy(accounts), do: Enum.count(accounts, &(&1.state == :ok))
end
