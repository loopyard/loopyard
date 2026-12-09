defmodule LoopyardWeb.AccountLive do
  @moduledoc """
  One Claude account: how full it is, what was spent on it, the agents on it
  and what each spent, its name, signing it in again.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Accounts, Agents, Fleet, Machines, SignIn}

  # Changes that arrive close together are read once.
  @settle 250

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Loopyard.id?(id) && Accounts.get(id) do
      %{} ->
        if connected?(socket) do
          Accounts.subscribe()
          Agents.subscribe()
          Machines.subscribe()
          SignIn.subscribe()
        end

        {:ok,
         socket
         |> assign(id: id, editing: nil, removing: false, sign_in: SignIn.state(), due: false)
         |> load()}

      _ ->
        {:ok, push_navigate(socket, to: ~p"/accounts")}
    end
  end

  defp load(socket) do
    case Accounts.get(socket.assigns.id) do
      nil ->
        push_navigate(socket, to: ~p"/accounts")

      account ->
        fleet = Fleet.snapshot()

        assign(socket,
          account: account,
          page_title: account.name,
          fleet: fleet,
          row: Enum.find(fleet.accounts, &(&1.account.id == account.id)),
          agents: Enum.filter(fleet.agents, &(&1.agent.account_id == account.id)),
          due: false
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

  # A token from `claude setup-token`, pasted: the plainest way in. The code
  # from a sign-in pasted here instead finishes that sign-in.
  def handle_event("token", %{"token" => token}, socket) do
    token = String.trim(token)

    cond do
      String.starts_with?(token, "sk-ant-") ->
        case Accounts.renew(socket.assigns.id, token) do
          {:ok, _} ->
            {:noreply,
             socket
             |> put_flash(:info, "Token saved. Agents use it from their next start.")
             |> load()}

          :error ->
            {:noreply, put_flash(socket, :error, "That token is cut short. Copy all of it.")}
        end

      mine?(SignIn.state(), socket.assigns.id) and SignIn.state().phase == :awaiting_code ->
        handle_event("sign_in_code", %{"code" => token}, socket)

      true ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "That is not a token: a token starts with sk-ant-. A code from Claude's sign-in only works while that sign-in waits; press Sign in again and paste the new code there."
         )}
    end
  end

  def handle_event("sign_in_cancel", _params, socket) do
    SignIn.cancel()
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
  def render(assigns) do
    ~H"""
    <.shell
      active={:accounts}
      socket={@socket}
      me={assigns[:me]}
      flash={@flash}
      title={@account.name}
      hero
      back={~p"/accounts"}
      back_label="Accounts"
    >
      <:sub>
        <%!-- One line: a long login ends in an ellipsis, and is whole under This account. --%>
        <.note class="truncate pt-1">
          {[@account.login || "Claude subscription", signed(@account)] |> Enum.join(" · ")}
        </.note>
        <p :if={Accounts.out?(@account)} class={["pt-2 text-body", tone_class(:bad)]}>
          Out of quota for now. Agents on it wait, or can be moved to another account.
        </p>
      </:sub>

      <.section label="Usage">
        <.note :if={Accounts.windows(@account) == []} quiet class="px-3 pb-3">
          Nothing reported yet. It shows after an agent's first turn on this account.
        </.note>
        <.figures id="account-figures">
          <.annunciator
            :for={window <- Accounts.windows(@account)}
            label={String.capitalize(window_name(window.name))}
          >
            {percent(window.used)}%
            <:note :if={until(window.resets_at)}>Resets {until(window.resets_at)}</:note>
            <:foot>
              <.gauge used={window.used} tone={window_tone(window)} label={window_name(window.name)} />
            </:foot>
          </.annunciator>
          <.annunciator :if={@row} label="Spent, 24 h">
            {money(@row.spent.day)}
            <:note>{money(@row.spent.week)} in 7 days</:note>
          </.annunciator>
          <.annunciator :if={@row} label="Working" tone={@row.working > 0 && :live}>
            {@row.working} of {@row.agents}
            <:note>{agents(@row.agents)} on it</:note>
          </.annunciator>
        </.figures>
      </.section>

      <.section id="account-agents" label={"Agents on " <> @account.name}>
        <.note :if={@agents == []} quiet class="px-3">None yet.</.note>
        <.board rows={@agents} prefix="account-agent-" at={@fleet.at} machines={@fleet.machines} />
      </.section>
      <:side>
        <.section label="This account" gutter>
          <div class={box_class()}>
            <.setting row="name" label="Name" value={@account.name} editing={@editing}>
              <form id="rename-account" phx-submit="rename" class="flex gap-2">
                <.input name="name" value={@account.name} aria-label="Name" autocomplete="off" />
                <.button type="submit" kind={:primary}>Save</.button>
              </form>
            </.setting>
            <.setting
              row="login"
              label="Claude login"
              value={@account.login || "Not noted"}
              editing={@editing}
            >
              <.note small class="pb-2">
                Claude does not say whose a sign-in token is, so note it here: the email you signed in to Claude with.
              </.note>
              <form id="note-account" phx-submit="note" class="flex gap-2">
                <.input
                  name="login"
                  value={@account.login}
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
              editing="sign_in"
            >
              <.note small class="pb-3">
                A sign-in lasts about a year. If Claude says it has expired, sign in again; the agents and the name stay.
              </.note>
              <.button :if={!mine?(@sign_in, @id) or @sign_in.phase == :failed} phx-click="sign_in">
                Sign in again
              </.button>
              <.sign_in_steps :if={mine?(@sign_in, @id)} state={@sign_in} />
              <form id="account-token" phx-submit="token" class="space-y-2 pt-6">
                <.note small>
                  Or paste a token: in a terminal, run <code class="literal">claude setup-token</code>, sign in, and copy the line it prints that starts with <code class="literal">sk-ant-</code>.
                </.note>
                <div class="flex gap-2">
                  <.input
                    type="password"
                    name="token"
                    value=""
                    literal
                    aria-label="Token"
                    placeholder="sk-ant-…"
                    autocomplete="off"
                  />
                  <.button type="submit">Save</.button>
                </div>
              </form>
            </.setting>
          </div>
          <.button
            kind={:danger}
            phx-click="remove"
          >
            {if @removing,
              do: "Press again to remove #{@account.name} and delete its token",
              else: "Remove account"}
          </.button>
        </.section>
      </:side>
    </.shell>
    """
  end
end
