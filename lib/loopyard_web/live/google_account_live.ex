defmodule LoopyardWeb.GoogleAccountLive do
  @moduledoc """
  Signing in with Google for a Gemini account (`Loopyard.GeminiSignIn`), and
  at `/accounts/:id/gemini` signing one in again. An API key instead is a
  page of its own (`LoopyardWeb.GeminiAccountLive`).
  """
  use LoopyardWeb, :live_view
  on_mount LoopyardWeb.OwnerOnly
  alias Loopyard.{Accounts, GeminiSignIn}

  @impl true
  def mount(params, _session, socket) do
    case target(params) do
      nil ->
        {:ok, push_navigate(socket, to: ~p"/inference")}

      target ->
        if connected?(socket) do
          GeminiSignIn.subscribe()
          ready(GeminiSignIn.state(), target)
        end

        {:ok,
         assign(socket,
           page_title: title(target),
           target: target,
           agent: LoopyardWeb.Reconnect.agent(params),
           sign_in: GeminiSignIn.state(),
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

  defp target(_params), do: {:new, ""}

  defp title({:new, _}), do: "Add a Gemini account"
  defp title({:account, id}), do: "Sign in to #{Accounts.get(id).name} again"

  # Got ready as the page opens, so the first thing to press is the way to
  # Google. One under way is left as it is, this page's or another's.
  defp ready(%{phase: phase}, _)
       when phase in [:starting, :installing, :awaiting_code, :exchanging],
       do: :ok

  defp ready(_state, target) do
    if Application.get_env(:loopyard, :sign_in_on_open, true), do: GeminiSignIn.start(target)
  end

  @impl true
  def handle_event("sign_in", _params, socket),
    do: {:noreply, said(socket, GeminiSignIn.start(socket.assigns.target))}

  def handle_event("sign_in_code", %{"code" => code}, socket),
    do: {:noreply, said(socket, GeminiSignIn.code(socket.assigns.target, code))}

  defp said(socket, :ok), do: assign(socket, error: nil)
  defp said(socket, {:error, text}), do: assign(socket, error: text)

  @impl true
  def handle_info({:sign_in, %{phase: :done, target: target, account: id}}, socket)
      when target == socket.assigns.target do
    GeminiSignIn.cancel(target)

    {text, path} =
      case target do
        {:new, _} ->
          {"Signed in to #{(Accounts.get(id) || %{name: "the account"}).name}.",
           if(setting_up?(), do: ~p"/agents/new", else: ~p"/accounts/#{id}")}

        {:account, _} ->
          {LoopyardWeb.Reconnect.done(), LoopyardWeb.Reconnect.back(socket.assigns.agent, id)}
      end

    {:noreply, socket |> put_flash(:info, text) |> push_navigate(to: path)}
  end

  def handle_info({:sign_in, state}, socket), do: {:noreply, assign(socket, sign_in: state)}
  def handle_info(_other, socket), do: {:noreply, socket}

  # As on the other sign-in pages: before the first agent, a step of setup.
  defp setting_up?, do: Loopyard.Agents.list() == []

  defp back({:new, _}), do: ~p"/accounts/new"
  defp back({:account, id}), do: ~p"/accounts/#{id}"

  defp key({:new, _}), do: ~p"/accounts/new/gemini/key"
  defp key({:account, id}), do: ~p"/accounts/#{id}/gemini/key"

  @impl true
  def render(assigns) do
    # What the sign-in is doing, when it is this page's.
    mine? = assigns.sign_in.target == assigns.target
    assigns = assign(assigns, phase: if(mine?, do: assigns.sign_in.phase, else: :idle))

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
      back={if @agent, do: ~p"/agents/#{@agent}", else: back(@target)}
      back_label={
        cond do
          @agent -> "Agent"
          match?({:account, _}, @target) -> "Account"
          setting_up?() -> "Connect an account"
          true -> "Add an account"
        end
      }
    >
      <LoopyardWeb.JoinHTML.setup show={setting_up?() and Accounts.list() == []} at={3}>
        <div class="space-y-mid px-mid">
          <.note>
            Loopyard runs Gemini agents on your Google account, through Google's Antigravity CLI. Connecting it takes a minute and three steps:
          </.note>
          <div id="google-sign-in" class="space-y-major pt-near">
            <.step
              n={1}
              label="Sign in with Google"
              hint="Google opens in a new tab. Choose your account and allow Antigravity, which is the name of Google's CLI."
            >
              <a
                :if={@phase == :awaiting_code}
                id="google-open"
                href={@sign_in.url}
                target="_blank"
                rel="noopener"
                data-shell="external"
                class={button_class(:primary)}
              >
                Sign in with Google ↗
              </a>
              <.button :if={@phase == :installing} kind={:primary} disabled>
                Installing Google's CLI…
              </.button>
              <.button :if={@phase == :starting} kind={:primary} disabled>
                Getting the sign-in ready…
              </.button>
              <.button :if={@phase == :exchanging} disabled>Signed in with Google</.button>
              <form
                :if={@phase in [:idle, :failed, :done]}
                id="google-start"
                phx-submit="sign_in"
              >
                <.alert :if={@phase == :failed} id="google-failed" class="mb-mid">
                  {@sign_in.error}
                </.alert>
                <.button type="submit" kind={:primary}>
                  {if @phase == :failed, do: "Try again", else: "Sign in with Google"}
                </.button>
              </form>
            </.step>
            <.step
              n={2}
              label="Copy the code Google gives you"
              hint="At the end Google's Antigravity page shows a code. Copy all of it and come back to this tab."
            >
            </.step>
            <.step
              n={3}
              label="Paste the code here"
              hint="That connects the account. Loopyard keeps it on this server and uses it wherever your agents run."
            >
              <form id="google-code" phx-submit="sign_in_code" class="flex gap-near">
                <.input
                  name="code"
                  literal
                  aria-label="Code from Google"
                  placeholder="Code from Google"
                  autocomplete="off"
                  autocapitalize="off"
                  spellcheck="false"
                />
                <.button
                  type="submit"
                  kind={:primary}
                  disabled={@phase == :exchanging}
                  phx-disable-with="Connecting…"
                >
                  {if @phase == :exchanging, do: "Connecting…", else: "Connect"}
                </.button>
              </form>
              <.alert :if={@error} id="google-error" class="mt-mid">{@error}</.alert>
              <.note small quiet class="pt-near">
                If there is no code to copy, paste the address of the page you ended on.
              </.note>
            </.step>
          </div>
          <.note small quiet class="pt-mid">
            Rather pay for what you use?
            <.link
              id="gemini-with-key"
              navigate={key(@target) <> if(@agent, do: "?agent=" <> @agent, else: "")}
              data-shell="push"
              class="underline"
            >
              Use a Gemini API key
            </.link>
          </.note>
        </div>
      </LoopyardWeb.JoinHTML.setup>
    </.shell>
    """
  end
end
