defmodule LoopyardWeb.GeminiAccountLive do
  @moduledoc """
  Adding a Gemini account with an API key from Google AI Studio, and at
  `/accounts/:id/gemini` giving one another key. Google is asked whether it
  takes the key before anything is kept.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Accounts, Gemini.Credentials}

  @keys "https://aistudio.google.com/api-keys"

  @impl true
  def mount(params, _session, socket) do
    case target(params) do
      nil ->
        {:ok, push_navigate(socket, to: ~p"/inference")}

      target ->
        {:ok,
         assign(socket,
           page_title: title(target),
           target: target,
           keys: @keys,
           checking: false,
           error: nil
         )}
    end
  end

  defp target(%{"id" => id}) do
    case Loopyard.id?(id) && Accounts.get(id) do
      %{kind: "gemini"} -> {:account, id}
      _ -> nil
    end
  end

  defp target(_params), do: :new

  defp title(:new), do: "Add a Gemini account"
  defp title({:account, id}), do: "Change the key for #{Accounts.get(id).name}"

  @impl true
  def handle_event("key", _params, %{assigns: %{checking: true}} = socket),
    do: {:noreply, socket}

  def handle_event("key", %{"key" => text}, socket) do
    case Credentials.parse(text) do
      {:ok, key, _} ->
        {:noreply,
         socket
         |> assign(checking: true, error: nil)
         |> start_async(:check, fn -> {key, elem(Credentials.check(key), 0)} end)}

      {:error, _} ->
        {:noreply,
         assign(socket, error: "That is not a whole Gemini API key. Copy it again in AI Studio.")}
    end
  end

  @impl true
  def handle_async(:check, {:ok, {key, :ok}}, socket),
    do: keep(socket.assigns.target, key, socket)

  def handle_async(:check, {:ok, {_key, {_, text}}}, socket),
    do: {:noreply, assign(socket, checking: false, error: text)}

  def handle_async(:check, {:exit, _}, socket),
    do:
      {:noreply,
       assign(socket, checking: false, error: "The key could not be checked. Try again.")}

  defp keep(:new, key, socket) do
    {:ok, account} = Accounts.connect("gemini", "", key)

    {:noreply,
     socket
     |> put_flash(:info, "Added #{account.name}.")
     |> push_navigate(to: if(setting_up?(), do: ~p"/agents/new", else: ~p"/inference"))}
  end

  defp keep({:account, id}, key, socket) do
    case Accounts.reconnect("gemini", id, key) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, "Key changed. Agents use it from their next start.")
         |> push_navigate(to: ~p"/accounts/#{id}")}

      _ ->
        {:noreply, push_navigate(socket, to: ~p"/inference")}
    end
  end

  # As on the other sign-in pages: before the first agent, a step of setup.
  defp setting_up?, do: Loopyard.Agents.list() == []

  defp back(:new), do: ~p"/accounts/new"
  defp back({:account, id}), do: ~p"/accounts/#{id}"

  @impl true
  def render(assigns) do
    ~H"""
    <.shell
      panes={assigns[:panes] == true}
      active={:accounts}
      socket={@socket}
      me={assigns[:person]}
      flash={@flash}
      narrow
      centered={setting_up?()}
      title={@page_title}
      back={back(@target)}
      back_label={
        cond do
          @target != :new -> "Account"
          setting_up?() -> "Connect an account"
          true -> "Add an account"
        end
      }
    >
      <LoopyardWeb.JoinHTML.setup show={setting_up?() and Accounts.list() == []} at={3}>
        <div class="space-y-mid px-mid">
          <.note>
            Loopyard runs Gemini agents with an API key from Google. Google bills the key for what it uses.
          </.note>
          <div id="gemini-sign-in" class="space-y-major pt-near">
            <.step
              n={1}
              label="Create a key in Google AI Studio"
              hint="Sign in with your Google account, choose Create API key and copy it. Gemini 4 Neon needs billing turned on for the key's project."
            >
              <a
                id="gemini-keys-open"
                href={@keys}
                target="_blank"
                rel="noopener"
                data-shell="external"
                class={button_class(:primary)}
              >
                Open Google AI Studio ↗
              </a>
            </.step>
            <.step
              n={2}
              label="Paste it here"
              hint="Loopyard checks it with Google, keeps it on this server, and uses it wherever your agents run."
            >
              <form id="gemini-key" phx-submit="key" class="flex gap-near">
                <.input
                  name="key"
                  type="password"
                  literal
                  aria-label="Gemini API key"
                  placeholder="API key"
                  autocomplete="off"
                  autocapitalize="off"
                  spellcheck="false"
                />
                <.button type="submit" kind={:primary} disabled={@checking}>
                  {cond do
                    @checking -> "Checking…"
                    @target == :new -> "Add"
                    true -> "Change"
                  end}
                </.button>
              </form>
              <.alert :if={@error} id="gemini-key-error" class="mt-mid">{@error}</.alert>
            </.step>
          </div>
        </div>
      </LoopyardWeb.JoinHTML.setup>
    </.shell>
    """
  end
end
