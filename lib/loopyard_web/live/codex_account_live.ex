defmodule LoopyardWeb.CodexAccountLive do
  @moduledoc """
  Adding a Codex account: signing in with ChatGPT (`Loopyard.CodexSignIn`,
  Codex's own device sign-in, run on this machine), or an OpenAI API key.

  Three steps, as the Claude sign-in has: open OpenAI's page, enter the
  code shown here, approve. Nothing is pasted back: the page goes on by
  itself once OpenAI says yes.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Accounts, CodexSignIn}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      CodexSignIn.subscribe()
      ready(CodexSignIn.state())
    end

    {:ok,
     assign(socket,
       page_title: "Add a Codex account",
       sign_in: CodexSignIn.state(),
       error: nil
     )}
  end

  # The code is made ready the moment the page opens, so the first thing to
  # do is open OpenAI's page. One already under way is left as it is.
  defp ready(%{phase: phase}) when phase in [:idle, :failed, :done] do
    if Application.get_env(:loopyard, :sign_in_on_open, true), do: CodexSignIn.start({:new, ""})
  end

  defp ready(_state), do: :ok

  @impl true
  def handle_event("start", _params, socket) do
    case CodexSignIn.start({:new, ""}) do
      :ok -> {:noreply, assign(socket, error: nil)}
      {:error, text} -> {:noreply, assign(socket, error: text)}
    end
  end

  def handle_event("key", %{"key" => key}, socket) do
    case Accounts.add_codex("", key) do
      {:ok, account} ->
        CodexSignIn.cancel()

        {:noreply,
         socket
         |> put_flash(:info, "Added #{account.name}.")
         |> push_navigate(to: after_adding())}

      {:error, _} ->
        {:noreply, assign(socket, error: "That is not an OpenAI API key. One starts with sk-.")}
    end
  end

  @impl true
  def handle_info({:codex_sign_in, %{phase: :done, account: id, target: {:new, _}}}, socket) do
    CodexSignIn.cancel()
    name = (Accounts.get(id) || %{name: "the account"}).name

    {:noreply,
     socket
     |> put_flash(:info, "Signed in to #{name}.")
     |> push_navigate(to: after_adding())}
  end

  def handle_info({:codex_sign_in, state}, socket), do: {:noreply, assign(socket, sign_in: state)}
  def handle_info(_other, socket), do: {:noreply, socket}

  defp after_adding,
    do: if(Loopyard.Agents.list() == [], do: ~p"/agents/new", else: ~p"/inference")

  @impl true
  def render(assigns) do
    assigns = assign(assigns, new?: match?({:new, _}, assigns.sign_in.target))

    ~H"""
    <.shell
      panes={assigns[:panes] == true}
      active={:accounts}
      socket={@socket}
      me={assigns[:person]}
      flash={@flash}
      narrow
      title="Add a Codex account"
      back={~p"/accounts/new"}
      back_label="Add an account"
    >
      <div class="space-y-mid px-mid">
        <.note>
          Loopyard runs Codex agents on your ChatGPT subscription. Signing in takes three steps:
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
          <.step n={2} label="Enter this code there" hint="It works once, for fifteen minutes.">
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

        <.section label="Or use an API key">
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
            Billed by OpenAI for what it uses, rather than your ChatGPT plan.
          </.note>
        </.section>
      </div>
    </.shell>
    """
  end
end
