defmodule LoopyardWeb.AccountsLive do
  @moduledoc "The Claude accounts: what each has left, adding one, removing one."
  use LoopyardWeb, :live_view

  alias Loopyard.{Accounts, SignIn}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Accounts.subscribe()
      SignIn.subscribe()
    end

    {:ok,
     socket
     |> assign(page_title: "Accounts", error: nil, name: "", added: 0, by_token: false)
     |> assign(sign_in: SignIn.state())
     |> load()}
  end

  defp load(socket) do
    accounts = Accounts.list()
    names = MapSet.new(accounts, & &1.name)

    agents = Loopyard.Agents.list()

    assign(socket,
      accounts: accounts,
      on: Map.new(accounts, fn a -> {a.id, Enum.count(agents, &(&1.account_id == a.id))} end),
      importable: Enum.reject(Accounts.importable(), &(&1 in names))
    )
  end

  @impl true
  def handle_event("add", %{"name" => name, "token" => token}, socket) do
    case Accounts.add(name, token) do
      {:ok, _account} ->
        {:noreply,
         socket
         # A new pair of boxes: the browser would otherwise keep the pasted
         # token sitting in the old one.
         |> assign(error: nil, name: "", added: socket.assigns.added + 1)
         |> put_flash(:info, "Added #{String.trim(name)}.")
         |> push_navigate(to: ~p"/accounts")}

      {:error, text} ->
        {:noreply, assign(socket, error: text, name: name)}
    end
  end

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

  def handle_event("by_token", _params, socket),
    do: {:noreply, update(socket, :by_token, &(not &1))}

  def handle_event("import", %{"name" => name}, socket) do
    case Accounts.import_v1(name) do
      {:ok, _account} -> {:noreply, socket |> put_flash(:info, "Imported #{name}.") |> load()}
      {:error, text} -> {:noreply, put_flash(socket, :error, text)}
    end
  end

  def handle_event("remove", %{"id" => id}, socket) do
    if Enum.any?(Loopyard.Agents.list(), &(&1.account_id == id)) do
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

  def handle_info({:sign_in, state}, socket), do: {:noreply, assign(socket, sign_in: state)}
  def handle_info(_changed, socket), do: {:noreply, load(socket)}

  defp agents_on(0), do: "No agents"
  defp agents_on(1), do: "1 agent"
  defp agents_on(n), do: "#{n} agents"

  @impl true
  def render(%{live_action: :new} = assigns) do
    ~H"""
    <.shell active={:accounts} socket={@socket} flash={@flash} narrow>
      <p class="px-3 pb-2 text-meta">
        <.link navigate={~p"/accounts"} class="text-neutral-500 hover:underline dark:text-neutral-400">
          ‹ Accounts
        </.link>
      </p>
      <.page_title title="Add an account" />
      <div class="space-y-4 px-3">
        <p
          :if={@error}
          role="alert"
          class="text-body text-brand-rose dark:text-brand-rose-bright"
        >
          {@error}
        </p>
        <form
          :if={@sign_in.phase in [:idle, :failed, :done] or match?({:account, _}, @sign_in.target)}
          id="sign-in-start"
          phx-submit="sign_in"
          class="space-y-4"
        >
          <p class="text-body text-neutral-600 dark:text-neutral-300">
            Name it, then sign in with Claude in your browser. Nothing to install and no terminal.
          </p>
          <.field label="Name">
            <input
              id={"sign-in-name-#{@added}"}
              type="text"
              name="name"
              value={@name}
              class={input_class()}
              autocomplete="off"
              placeholder="personal, work, …"
            />
          </.field>
          <.button type="submit" kind={:primary}>Sign in with Claude</.button>
        </form>
        <.sign_in_steps :if={match?({:new, _}, @sign_in.target)} state={@sign_in} />

        <div class="border-t border-black/10 pt-2 dark:border-white/10">
          <button
            type="button"
            phx-click="by_token"
            aria-expanded={to_string(@by_token)}
            class="focus-ring flex min-h-11 w-full items-center gap-3 text-left text-body text-neutral-600 md:min-h-9 dark:text-neutral-300"
          >
            <span class="flex-1">Paste a token instead</span>
            <span aria-hidden="true">{if @by_token, do: "⌄", else: "›"}</span>
          </button>
          <form :if={@by_token} id="add-account" phx-submit="add" class="space-y-4 pt-2">
            <p class="text-meta text-neutral-600 dark:text-neutral-300">
              In a terminal signed in to that account, run
              <code class="font-mono">claude setup-token</code>
              and paste what it prints. It stays on this machine, in a file only you can read.
            </p>
            <.field label="Name">
              <input
                id={"account-name-#{@added}"}
                type="text"
                name="name"
                value={@name}
                class={input_class()}
                autocomplete="off"
              />
            </.field>
            <.field label="Token">
              <input
                id={"account-token-#{@added}"}
                type="password"
                name="token"
                value=""
                class={input_class()}
                autocomplete="off"
              />
            </.field>
            <.button type="submit">Add account</.button>
          </form>
        </div>
      </div>
    </.shell>
    """
  end

  def render(assigns) do
    ~H"""
    <.shell active={:accounts} socket={@socket} flash={@flash}>
      <.page_title title="Accounts" />
      <p :if={@accounts == []} class="px-3 pb-6 text-body text-neutral-600 dark:text-neutral-300">
        No accounts yet. Add each Claude subscription once; agents can then run on any of them, and move between them.
      </p>
      <ul class={tiles_class()}>
        <li :for={account <- @accounts} class="min-w-0" id={"account-" <> account.id}>
          <.link
            navigate={~p"/accounts/#{account.id}"}
            class={[tile_class(), "focus-ring h-full hover:bg-black/5 dark:hover:bg-white/10"]}
          >
            <span class="flex items-center gap-3">
              <span class="min-w-0 flex-1 truncate text-lead font-semibold">{account.name}</span>
              <span
                :if={Accounts.out?(account)}
                class="flex-none text-meta font-medium text-brand-rose dark:text-brand-rose-bright"
              >
                Out of quota
              </span>
            </span>
            <span class="truncate pt-1 text-meta text-neutral-500 dark:text-neutral-400">
              {[account.login, agents_on(@on[account.id])] |> Enum.filter(& &1) |> Enum.join(" · ")}
            </span>
            <span
              :if={Accounts.windows(account) == []}
              class="pt-3 text-meta text-neutral-500 dark:text-neutral-400"
            >
              No usage reported yet. It shows after an agent's first turn on this account.
            </span>
            <span class="block space-y-3 pt-3">
              <.meter :for={window <- Accounts.windows(account)} window={window} />
            </span>
          </.link>
        </li>
        <.add_tile to={~p"/accounts/new"} label="Add an account" />
      </ul>

      <section :if={@importable != []} class="pt-10">
        <.group_label label="Already signed in with Loopyard 1" />
        <ul class={box_class()}>
          <li :for={name <- @importable} class="flex min-h-row items-center gap-3 px-3">
            <span class="flex-1 text-body">{name}</span>
            <.button phx-click="import" phx-value-name={name}>Import</.button>
          </li>
        </ul>
      </section>
    </.shell>
    """
  end
end
