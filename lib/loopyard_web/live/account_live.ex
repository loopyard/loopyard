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

        {:ok, socket |> assign(id: id, editing: nil, sign_in: SignIn.state()) |> load()}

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

  defp signed(%{signed_at: at}) when is_integer(at), do: "Signed in " <> ago(at)
  defp signed(%{created_at: at}) when is_integer(at), do: "Added " <> ago(at)
  defp signed(_account), do: "Signed in"

  @impl true
  def render(assigns) do
    ~H"""
    <.shell active={:accounts} socket={@socket} me={assigns[:me]} flash={@flash}>
      <p class="px-3 pb-2 text-meta">
        <.link navigate={~p"/accounts"} class="text-neutral-500 hover:underline dark:text-neutral-400">
          ‹ Accounts
        </.link>
      </p>
      <header class="px-3 pb-8">
        <h1 class="text-hero font-semibold">{@account.name}</h1>
        <p class="pt-1 text-body text-neutral-600 dark:text-neutral-300">
          {[@account.login || "Claude subscription", signed(@account)] |> Enum.join(" · ")}
        </p>
        <p
          :if={Accounts.out?(@account)}
          class="pt-2 text-body font-medium text-brand-rose dark:text-brand-rose-bright"
        >
          Out of quota for now. Agents on it wait, or can be moved to another account.
        </p>
      </header>

      <section>
        <.group_label label="Usage" />
        <p
          :if={Accounts.windows(@account) == []}
          class="px-3 text-body text-neutral-500 dark:text-neutral-400"
        >
          Nothing reported yet. It shows after an agent's first turn on this account.
        </p>
        <ul class={tiles_class()}>
          <li :for={window <- Accounts.windows(@account)} class={tile_class()}>
            <p class="text-meta text-neutral-500 dark:text-neutral-400">
              {String.capitalize(window_name(window.name))}
            </p>
            <p class="pb-3 text-hero font-semibold">{percent(window.used)}%</p>
            <.meter window={window} />
          </li>
        </ul>
      </section>

      <section class="pt-8">
        <.group_label label={"Agents on " <> @account.name} />
        <p :if={@agents == []} class="px-3 text-body text-neutral-500 dark:text-neutral-400">
          None yet.
        </p>
        <ul :if={@agents != []} class={tiles_class()}>
          <li :for={agent <- @agents} class="min-w-0">
            <.link
              navigate={~p"/agents/#{agent.id}"}
              class={[tile_class(), "focus-ring hover:bg-black/5 dark:hover:bg-white/10"]}
            >
              <span class="flex items-center gap-3">
                <span class="min-w-0 flex-1 truncate text-body font-semibold">{agent.name}</span>
                <.status status={@statuses[agent.id]} />
              </span>
              <span class="flex items-center gap-2 pt-1 text-meta text-neutral-500 dark:text-neutral-400">
                <.folder_icon class="h-4 w-4" />
                <span class="min-w-0 truncate font-mono">{short_folder(agent.folder)}</span>
              </span>
            </.link>
          </li>
        </ul>
      </section>
      <:side>
        <.group_label label="This account" />
        <div class="space-y-6 px-3">
          <div class={box_class()}>
            <.setting row="name" label="Name" value={@account.name} editing={@editing}>
              <form id="rename-account" phx-submit="rename" class="flex gap-2">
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
            </.setting>
            <.setting
              row="login"
              label="Claude login"
              value={@account.login || "Not noted"}
              editing={@editing}
            >
              <p class="pb-2 text-meta text-neutral-600 dark:text-neutral-300">
                Claude does not say whose a sign-in token is, so note it here: the email you signed in to Claude with.
              </p>
              <form id="note-account" phx-submit="note" class="flex gap-2">
                <input
                  type="text"
                  name="login"
                  value={@account.login}
                  class={input_class()}
                  aria-label="Claude login"
                  autocomplete="off"
                  placeholder="you@example.com"
                />
                <.button type="submit" kind={:primary}>Save</.button>
              </form>
            </.setting>
            <.setting
              row="sign_in"
              label="Sign-in"
              value={signed(@account)}
              editing={if mine?(@sign_in, @id), do: "sign_in", else: @editing}
            >
              <p class="pb-3 text-meta text-neutral-600 dark:text-neutral-300">
                A sign-in lasts about a year. If Claude says it has expired, sign in again; the agents and the name stay.
              </p>
              <.button :if={!mine?(@sign_in, @id) or @sign_in.phase == :failed} phx-click="sign_in">
                Sign in again
              </.button>
              <.sign_in_steps :if={mine?(@sign_in, @id)} state={@sign_in} />
            </.setting>
          </div>
          <.button
            kind={:danger}
            phx-click="remove"
            data-confirm={"Remove #{@account.name}? Its token is deleted from this machine."}
          >
            Remove account
          </.button>
        </div>
      </:side>
    </.shell>
    """
  end
end
