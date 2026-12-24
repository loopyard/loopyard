defmodule LoopyardWeb.ClaudeAccountLive do
  @moduledoc "Connect a new Claude account without subscribing unrelated pages to its login."
  use LoopyardWeb, :live_view
  alias Loopyard.{Accounts, SignIn}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: SignIn.subscribe()

    {:ok,
     socket |> assign(page_title: title(:claude), error: nil, sign_in: SignIn.state()) |> ready()}
  end

  defp title(:new), do: if(setting_up?(), do: "Connect an account", else: "Add an account")
  defp title(:claude), do: "Add a Claude account"

  # Opening the page to add an account gets the sign-in ready at once, so
  # the first thing pressed is the link to Claude itself and not a button
  # that then shows another button. Left alone when one is already under way.
  defp ready(%{assigns: %{live_action: :claude, sign_in: %{phase: phase}}} = socket)
       when phase in [:idle, :failed, :done] do
    if connected?(socket) and Application.get_env(:loopyard, :sign_in_on_open, true) do
      SignIn.start({:new, ""})
      assign(socket, sign_in: SignIn.state())
    else
      socket
    end
  end

  defp ready(socket), do: socket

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
        SignIn.cancel({:new, ""})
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
    case SignIn.code({:new, ""}, String.trim(code)) do
      :ok -> {:noreply, assign(socket, error: nil)}
      {:error, text} -> {:noreply, assign(socket, error: text)}
    end
  end

  def handle_event("sign_in_cancel", _params, socket) do
    SignIn.cancel({:new, ""})
    {:noreply, assign(socket, error: nil)}
  end

  @impl true
  # A new account signed in: back to the accounts (the app's sheet closes on it).
  def handle_info({:sign_in, %{phase: :done, target: {:new, _}, account: id}}, socket) do
    SignIn.cancel({:new, ""})

    name = (Accounts.get(id) || %{name: "the account"}).name

    {:noreply,
     socket
     |> put_flash(:info, "Signed in to #{name}.")
     |> push_navigate(to: after_adding(~p"/accounts/#{id}"))}
  end

  # The sign-in address, the moment Claude gives it: opened at once in the
  # browser (in the app, Safari), so there is no link to find. The button
  # stays for when it did not open.
  def handle_info(
        {:sign_in, %{phase: :awaiting_code, target: {:new, _}, url: url} = state},
        socket
      )
      when is_binary(url) do
    socket =
      if socket.assigns.sign_in.url != url and String.starts_with?(url, "https://"),
        do: Hyperkit.Shell.open_outside(socket, url),
        else: socket

    {:noreply, assign(socket, sign_in: state)}
  end

  def handle_info({:sign_in, state}, socket), do: {:noreply, assign(socket, sign_in: state)}
  # While this Loopyard is still new (no agent has ever been made), adding
  # an account is a step of setting it up, and the next is the first agent.
  defp after_adding(otherwise), do: if(setting_up?(), do: ~p"/agents/new", else: otherwise)
  defp setting_up?, do: Loopyard.Agents.list() == []

  @impl true
  def render(%{live_action: :claude} = assigns) do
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
      title={title(:claude)}
      back={~p"/accounts/new"}
      back_label={title(:new)}
    >
      <LoopyardWeb.JoinHTML.setup show={setting_up?() and Loopyard.Accounts.list() == []} at={3}>
        <div class="space-y-mid px-mid">
          <.note>
            Loopyard runs Claude agents on your Claude subscription. Connecting it takes a minute and three steps:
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
              <.button :if={@new? and @sign_in.phase == :installing} kind={:primary} disabled>
                Installing Claude Code…
              </.button>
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
end
