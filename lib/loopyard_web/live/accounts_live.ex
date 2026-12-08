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
       by_token: false,
       due: false
     )
     |> assign(sign_in: SignIn.state())
     |> load()}
  end

  defp load(socket) do
    fleet = Fleet.snapshot()
    names = MapSet.new(fleet.accounts, & &1.account.name)

    assign(socket,
      fleet: fleet,
      importable: Enum.reject(Accounts.importable(), &(&1 in names)),
      due: false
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
          <.note>
            Name it, then sign in with Claude in your browser. Nothing to install and no terminal.
          </.note>
          <.field label="Name">
            <.input
              id={"sign-in-name-#{@added}"}
              name="name"
              value={@name}
              autocomplete="off"
              placeholder="personal, work, …"
            />
          </.field>
          <.button type="submit" kind={:primary}>Sign in with Claude</.button>
        </form>
        <.sign_in_steps :if={match?({:new, _}, @sign_in.target)} state={@sign_in} />

        <div class="pt-6">
          <button
            type="button"
            phx-click="by_token"
            aria-expanded={to_string(@by_token)}
            class={[
              "focus-ring flex min-h-11 w-full items-center gap-3 text-left text-body md:min-h-9",
              soft_class()
            ]}
          >
            <span class="flex-1">Paste a token instead</span>
            <span aria-hidden="true">{if @by_token, do: "⌄", else: "›"}</span>
          </button>
          <form :if={@by_token} id="add-account" phx-submit="add" class="space-y-4 pt-2">
            <.note small>
              In a terminal signed in to that account, run
              <code class="literal">claude setup-token</code>
              and paste what it prints. It stays on this machine, in a file only you can read.
            </.note>
            <.field label="Name">
              <.input id={"account-name-#{@added}"} name="name" value={@name} autocomplete="off" />
            </.field>
            <.field label="Token">
              <.input
                id={"account-token-#{@added}"}
                type="password"
                name="token"
                value=""
                literal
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
      <.note :if={@fleet.accounts == []} class="px-3 pb-6">
        No accounts yet. Add each Claude subscription once; agents can then run on any of them, and move between them.
      </.note>
      <ul class="grid gap-3 px-3 md:grid-cols-2 2xl:grid-cols-3">
        <.account_card
          :for={row <- @fleet.accounts}
          id={"account-" <> row.account.id}
          row={row}
          agents={@fleet.agents}
        />
      </ul>

      <.section :if={@importable != []} label="From Loopyard 1">
        <.rows>
          <.row :for={name <- @importable}>
            <span class="block">Loopyard 1 is signed in as {name}</span>
            <span class={["block text-meta", quiet_class()]}>
              Add that sign-in here as an account, without signing in again.
            </span>
            <:trail>
              <.button phx-click="import" phx-value-name={name}>Use this sign-in</.button>
            </:trail>
          </.row>
        </.rows>
      </.section>
    </.shell>
    """
  end
end
