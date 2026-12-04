defmodule LoopyardWeb.AccountLive do
  @moduledoc "One Claude account: how full it is, the agents on it, its name, signing it in again."
  use LoopyardWeb, :live_view

  alias Loopyard.{Accounts, Agents, SignIn}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Loopyard.id?(id) && Accounts.get(id) do
      %{} ->
        if connected?(socket) do
          Accounts.subscribe()
          Agents.subscribe()
          SignIn.subscribe()
        end

        {:ok, socket |> assign(id: id, renaming: false, sign_in: SignIn.state()) |> load()}

      _ ->
        {:ok, push_navigate(socket, to: ~p"/accounts")}
    end
  end

  defp load(socket) do
    case Accounts.get(socket.assigns.id) do
      nil ->
        push_navigate(socket, to: ~p"/accounts")

      account ->
        agents = Enum.filter(Agents.list(), &(&1.account_id == account.id))

        assign(socket,
          account: account,
          page_title: account.name,
          agents: agents,
          statuses: Map.new(agents, &{&1.id, Agents.status(&1)})
        )
    end
  end

  @impl true
  def handle_event("renaming", _params, socket),
    do: {:noreply, update(socket, :renaming, &(not &1))}

  def handle_event("rename", %{"name" => name}, socket) do
    case Accounts.rename(socket.assigns.id, name) do
      {:ok, _account} -> {:noreply, socket |> assign(renaming: false) |> load()}
      _ -> {:noreply, put_flash(socket, :error, "Give the account a name.")}
    end
  end

  def handle_event("sign_in", _params, socket) do
    case SignIn.start({:account, socket.assigns.id}) do
      :ok -> {:noreply, socket}
      {:error, text} -> {:noreply, put_flash(socket, :error, text)}
    end
  end

  def handle_event("sign_in_code", %{"code" => code}, socket) do
    case SignIn.code(code) do
      :ok -> {:noreply, clear_flash(socket)}
      {:error, text} -> {:noreply, put_flash(socket, :error, text)}
    end
  end

  def handle_event("sign_in_cancel", _params, socket) do
    SignIn.cancel()
    {:noreply, socket}
  end

  def handle_event("remove", _params, socket) do
    if socket.assigns.agents != [] do
      {:noreply,
       put_flash(socket, :error, "Agents still use this account. Move them to another first.")}
    else
      Accounts.remove(socket.assigns.id)
      {:noreply, push_navigate(socket, to: ~p"/accounts")}
    end
  end

  @impl true
  def handle_info(
        {:sign_in, %{phase: :done, target: {:account, id}}},
        %{assigns: %{id: id}} = socket
      ) do
    SignIn.cancel()

    {:noreply,
     socket
     |> assign(sign_in: SignIn.state())
     |> put_flash(:info, "Signed in again. Agents use the new token from their next start.")}
  end

  def handle_info({:sign_in, state}, socket), do: {:noreply, assign(socket, sign_in: state)}

  def handle_info({:agent_status, id, status}, socket),
    do:
      {:noreply,
       update(socket, :statuses, &if(Map.has_key?(&1, id), do: Map.put(&1, id, status), else: &1))}

  def handle_info(_changed, socket), do: {:noreply, load(socket)}

  defp mine?(%{target: {:account, id}}, id), do: true
  defp mine?(_state, _id), do: false

  @impl true
  def render(assigns) do
    ~H"""
    <.shell active={:accounts} socket={@socket} flash={@flash}>
      <p class="px-3 pb-2 text-meta">
        <.link navigate={~p"/accounts"} class="text-neutral-500 hover:underline dark:text-neutral-400">
          ‹ Accounts
        </.link>
      </p>
      <.page_title title={@account.name}>
        <:action>
          <span
            :if={Accounts.out?(@account)}
            class="text-meta font-medium text-brand-rose dark:text-brand-rose-bright"
          >
            Out of quota for now
          </span>
        </:action>
      </.page_title>

      <section class="max-w-2xl">
        <.group_label label="Usage" />
        <div class="space-y-3 px-3">
          <p
            :if={Accounts.windows(@account) == []}
            class="text-body text-neutral-500 dark:text-neutral-400"
          >
            Nothing reported yet. It shows after an agent's first turn on this account.
          </p>
          <.meter :for={window <- Accounts.windows(@account)} window={window} />
        </div>
      </section>

      <section class="pt-8">
        <.group_label label={"Agents on " <> @account.name} />
        <p :if={@agents == []} class="px-3 text-body text-neutral-500 dark:text-neutral-400">
          None.
        </p>
        <ul :if={@agents != []} class={[box_class(), "max-w-2xl"]}>
          <li :for={agent <- @agents}>
            <.link
              navigate={~p"/agents/#{agent.id}"}
              class="focus-ring flex min-h-11 items-center gap-3 px-3 py-1 text-body hover:bg-black/5 dark:hover:bg-white/10"
            >
              <span class="min-w-0 flex-1 truncate">{agent.name}</span>
              <.status status={@statuses[agent.id]} />
            </.link>
          </li>
        </ul>
      </section>
      <:side>
        <.group_label label="This account" />
        <div class="space-y-6 px-3">
          <div>
            <.button :if={!@renaming} phx-click="renaming">Rename</.button>
            <form :if={@renaming} id="rename-account" phx-submit="rename" class="flex gap-2">
              <input
                type="text"
                name="name"
                value={@account.name}
                class={input_class()}
                aria-label="Name"
                autocomplete="off"
              />
              <.button type="submit" kind={:primary}>Save</.button>
            </form>
          </div>
          <div class="space-y-3">
            <p class="text-body text-neutral-600 dark:text-neutral-300">
              If Claude says this account's sign-in has expired, sign in again here. Its agents and its name stay.
            </p>
            <.button :if={!mine?(@sign_in, @id) or @sign_in.phase == :failed} phx-click="sign_in">
              Sign in again
            </.button>
            <.sign_in_steps :if={mine?(@sign_in, @id)} state={@sign_in} />
          </div>
          <div>
            <.button
              kind={:danger}
              phx-click="remove"
              data-confirm={"Remove #{@account.name}? Its token is deleted from this machine."}
            >
              Remove account
            </.button>
          </div>
        </div>
      </:side>
    </.shell>
    """
  end
end
