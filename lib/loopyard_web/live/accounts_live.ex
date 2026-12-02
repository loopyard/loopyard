defmodule LoopyardWeb.AccountsLive do
  @moduledoc "The Claude accounts: what each has left, adding one, removing one."
  use LoopyardWeb, :live_view

  alias Loopyard.Accounts

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Accounts.subscribe()
    {:ok, socket |> assign(page_title: "Accounts", error: nil, name: "", added: 0) |> load()}
  end

  defp load(socket) do
    accounts = Accounts.list()
    names = MapSet.new(accounts, & &1.name)

    assign(socket,
      accounts: accounts,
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
         |> load()}

      {:error, text} ->
        {:noreply, assign(socket, error: text, name: name)}
    end
  end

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
  def handle_info(_changed, socket), do: {:noreply, load(socket)}

  @impl true
  def render(assigns) do
    ~H"""
    <.shell active={:accounts} flash={@flash}>
      <.page_title title="Accounts" />
      <p :if={@accounts == []} class="px-3 pb-6 text-body text-neutral-600 dark:text-neutral-300">
        No accounts yet. Add each Claude subscription once; agents can then run on any of them, and move between them.
      </p>
      <ul class="space-y-px">
        <li
          :for={account <- @accounts}
          class="flex min-h-row items-center gap-3 rounded-lg px-3 py-2"
          id={"account-" <> account.id}
        >
          <div class="min-w-0 flex-1">
            <p class="truncate text-body font-medium">{account.name}</p>
            <p
              :if={Accounts.windows(account) == []}
              class="text-meta text-neutral-500 dark:text-neutral-400"
            >
              No usage reported yet. It shows after an agent's first turn on this account.
            </p>
            <p
              :for={window <- Accounts.windows(account)}
              class="text-meta text-neutral-500 dark:text-neutral-400"
            >
              {round(window.used * 100)}% of {window_name(window.name)} used · resets {until(
                window.resets_at
              )}
            </p>
            <p
              :if={Accounts.out?(account)}
              class="text-meta font-medium text-brand-rose dark:text-brand-rose-bright"
            >
              Out of quota for now.
            </p>
          </div>
          <.button
            kind={:danger}
            phx-click="remove"
            phx-value-id={account.id}
            data-confirm={"Remove #{account.name}? Its token is deleted from this machine."}
          >
            Remove
          </.button>
        </li>
      </ul>

      <section class="pt-10">
        <.group_label label="Add an account" />
        <div class="px-3">
          <p class="pb-4 text-body text-neutral-600 dark:text-neutral-300">
            In a terminal signed in to that account, run
            <code class="font-mono">claude setup-token</code>
            and paste what it prints. The token stays on this machine, in a file only you can read, and is
            handed to an agent's process when it starts.
          </p>
          <form id="add-account" phx-submit="add" class="space-y-4">
            <p :if={@error} role="alert" class="text-body text-brand-rose dark:text-brand-rose-bright">
              {@error}
            </p>
            <.field label="Name">
              <input
                id={"account-name-#{@added}"}
                type="text"
                name="name"
                value={@name}
                class={input_class()}
                autocomplete="off"
                placeholder="personal, work, …"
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
            <.button type="submit" kind={:primary}>Add account</.button>
          </form>
        </div>
      </section>

      <section :if={@importable != []} class="pt-10">
        <.group_label label="Already signed in with Loopyard 1" />
        <ul class="space-y-px">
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
