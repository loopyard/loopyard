defmodule LoopyardWeb.CodexAccountLive do
  @moduledoc """
  Adding a Codex account: signing in with ChatGPT (`Loopyard.CodexSignIn`,
  Codex's own device sign-in, run on this machine), or an OpenAI API key.
  At `/accounts/:id/codex`, the same steps sign an account in again.

  Three steps, as the Claude sign-in has: open OpenAI's page, enter the
  code shown here, approve. Nothing is pasted back: the page goes on by
  itself once OpenAI says yes.
  """
  use LoopyardWeb, :live_view
  on_mount LoopyardWeb.OwnerOnly

  alias Loopyard.{Accounts, CodexSignIn}

  @impl true
  def mount(params, _session, socket) do
    case target(params) do
      nil ->
        {:ok, push_navigate(socket, to: ~p"/inference")}

      target ->
        if connected?(socket) do
          CodexSignIn.subscribe()
          ready(CodexSignIn.state(), target)
        end

        {:ok,
         assign(socket,
           page_title: title(target),
           target: target,
           agent: LoopyardWeb.Reconnect.agent(params),
           sign_in: CodexSignIn.state(),
           error: nil
         )}
    end
  end

  # A new account, or signing one in again: only a Codex account, and one
  # that is there.
  defp target(%{"id" => id}) do
    case Loopyard.id?(id) && Accounts.get(id) do
      %{kind: "codex"} -> {:account, id}
      _ -> nil
    end
  end

  defp target(_params), do: {:new, ""}

  defp title({:new, _}), do: "Add a Codex account"
  defp title({:account, id}), do: "Sign in to #{Accounts.get(id).name} again"

  # The code is made ready the moment the page opens, so the first thing to
  # do is open OpenAI's page. One already under way for this same thing is
  # left as it is.
  defp ready(%{phase: phase}, _) when phase in [:starting, :installing, :awaiting], do: :ok

  defp ready(_state, target) do
    if Application.get_env(:loopyard, :sign_in_on_open, true), do: CodexSignIn.start(target)
  end

  @impl true
  def handle_event("start", _params, socket) do
    case CodexSignIn.start(socket.assigns.target) do
      :ok -> {:noreply, assign(socket, error: nil)}
      {:error, text} -> {:noreply, assign(socket, error: text)}
    end
  end

  def handle_event("key", _, %{assigns: %{target: {:account, _}}} = socket),
    do: {:noreply, socket}

  def handle_event("key", %{"key" => key}, socket) do
    case Accounts.add_codex("", key) do
      {:ok, account} ->
        CodexSignIn.cancel(socket.assigns.target)

        {:noreply,
         socket
         |> put_flash(:info, "Added #{account.name}.")
         |> push_navigate(to: after_adding())}

      {:error, _} ->
        {:noreply, assign(socket, error: "That is not an OpenAI API key. One starts with sk-.")}
    end
  end

  @impl true
  def handle_info({:codex_sign_in, %{phase: :done, target: target}}, socket)
      when target != socket.assigns.target, do: {:noreply, socket}

  def handle_info({:codex_sign_in, %{phase: :done, account: id, target: {:new, _}}}, socket) do
    CodexSignIn.cancel(socket.assigns.target)
    name = (Accounts.get(id) || %{name: "the account"}).name

    {:noreply,
     socket
     |> put_flash(:info, "Signed in to #{name}.")
     |> push_navigate(to: after_adding())}
  end

  def handle_info({:codex_sign_in, %{phase: :done, target: {:account, id}}}, socket) do
    CodexSignIn.cancel(socket.assigns.target)

    {:noreply,
     socket
     |> put_flash(:info, LoopyardWeb.Reconnect.done())
     |> push_navigate(to: LoopyardWeb.Reconnect.back(socket.assigns.agent, id))}
  end

  def handle_info({:codex_sign_in, state}, socket), do: {:noreply, assign(socket, sign_in: state)}
  def handle_info(_other, socket), do: {:noreply, socket}

  defp after_adding, do: if(setting_up?(), do: ~p"/agents/new", else: ~p"/inference")

  # As on the Claude page: before the first agent, this is a step of setup.
  defp setting_up?, do: Loopyard.Agents.list() == []

  defp back({:new, _}), do: ~p"/accounts/new"
  defp back({:account, id}), do: ~p"/accounts/#{id}"

  @impl true
  def render(assigns) do
    # Whether what the sign-in is doing is this page's.
    assigns = assign(assigns, new?: assigns.sign_in.target == assigns.target)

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
          not match?({:new, _}, @target) -> "Account"
          setting_up?() -> "Connect an account"
          true -> "Add an account"
        end
      }
    >
      <LoopyardWeb.JoinHTML.setup show={setting_up?() and Accounts.list() == []} at={3}>
        <div class="space-y-mid px-mid">
          <.note>
            Loopyard runs Codex agents on your own ChatGPT account. Signing in takes three steps:
          </.note>
          <div id="codex-sign-in" class="space-y-major pt-near">
            <.step
              n={1}
              label="Open OpenAI's sign-in page"
              hint="On any device. Sign in with your ChatGPT account there."
            >
              <a
                :if={@new? and @sign_in.phase == :awaiting}
                id="codex-sign-in-open"
                href={@sign_in.url}
                target="_blank"
                rel="noopener"
                data-shell="external"
                class={button_class(:primary)}
              >
                Open OpenAI ↗
              </a>
              <.button :if={@new? and @sign_in.phase == :installing} kind={:primary} disabled>
                Installing Codex on this machine…
              </.button>
              <.button :if={@new? and @sign_in.phase == :starting} kind={:primary} disabled>
                Getting the sign-in ready…
              </.button>
              <form
                :if={!@new? or @sign_in.phase in [:idle, :failed, :done]}
                id="codex-sign-in-start"
                phx-submit="start"
              >
                <.alert :if={@new? and @sign_in.phase == :failed} class="mb-mid">
                  {@sign_in.error}
                </.alert>
                <.button type="submit" kind={:primary}>
                  {if @new? and @sign_in.phase == :failed, do: "Try again", else: "Get a code"}
                </.button>
              </form>
            </.step>
            <.step
              n={2}
              label="Enter this code there"
              hint="It works once, for fifteen minutes. If device code login is off, enable it in ChatGPT under Settings → Security or ask your workspace admin."
            >
              <.code
                :if={@new? and @sign_in.phase == :awaiting}
                id="codex-code"
                copy
                text={@sign_in.code}
              />
            </.step>
            <.step
              n={3}
              label="Approve, and come back"
              hint="This page goes on by itself once OpenAI says yes. Loopyard keeps the sign-in on this machine."
            >
              <p
                :if={@new? and @sign_in.phase == :awaiting}
                id="codex-waiting"
                role="status"
                class={["text-body", quiet_class()]}
              >
                Waiting for your approval…
              </p>
            </.step>
          </div>
        </div>

        <.section :if={match?({:new, _}, @target)} label="Or use an API key" gutter>
          <form id="codex-key" phx-submit="key" class="flex gap-near">
            <.input
              name="key"
              type="password"
              literal
              aria-label="OpenAI API key"
              placeholder="sk-…"
              autocomplete="off"
              autocapitalize="off"
              spellcheck="false"
            />
            <.button type="submit" kind={:primary}>Add</.button>
          </form>
          <.alert :if={@error} class="mt-mid">{@error}</.alert>
          <.note small quiet class="pt-near">
            What it uses counts on your OpenAI API account, not on your ChatGPT plan.
          </.note>
        </.section>
      </LoopyardWeb.JoinHTML.setup>
    </.shell>
    """
  end
end
