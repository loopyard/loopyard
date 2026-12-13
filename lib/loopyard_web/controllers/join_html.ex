defmodule LoopyardWeb.JoinHTML do
  @moduledoc """
  The pages a link opens (`LoopyardWeb.JoinController`): a few short steps,
  each one thing.

  1. **Connected.** Someone who arrives over the network has just clicked
     through their browser's warning about this server's certificate. The
     first page says that it worked and shows the server they reached (its
     name, its address, the end of its key), with one button to go on.
  2. **You.** A new person says their name; a device being added to someone
     already here is told who it is.
  3. For the first owner, setup goes on to their Claude account, which is
     the Accounts page's to do.

  The steps are drawn at the top so it reads as one short thing with an end.
  """
  use LoopyardWeb, :html

  def show(assigns) do
    ~H"""
    <main class="flex min-h-dvh items-center justify-center">
      <div class={Flow.column_class(@what in [:owner, :person])}>
        <div class={
          @what in [:owner, :person] &&
            "md:grid md:grid-cols-[13rem_24rem] md:justify-center md:gap-apart"
        }>
          <div>
            <Brand.logo
              mark_class="h-8 w-8 flex-none"
              wordmark_class="text-title font-semibold tracking-tight"
            />
            <.checklist
              :if={@what in [:owner, :person]}
              title={list_title(@what, @server)}
              steps={step_names(@what)}
              at={if @step == :arrived, do: 1, else: 2}
            />
          </div>
          <div class="min-w-0">
            <.spent :if={@what == :spent} set_up?={@set_up?} />

            <%!-- 1. Arrived. --%>
            <div :if={@what != :spent and @step == :arrived} id="join-connected" class="pt-major">
              <h1 class="text-title font-semibold">
                {if @secure?, do: "You're securely connected", else: "You're connected"}
              </h1>
              <.note class="pt-mid">
                {if @secure?,
                  do:
                    "That warning was your browser not knowing #{@server}'s certificate, which it made itself. You are through it, and this is what you reached:",
                  else: "This is the Loopyard on this computer."}
              </.note>

              <.server_card server={@server} host={@host} secure?={@secure?} key_tail={@key_tail} />
              <.note :if={@secure?} small quiet class="pt-mid">
                The same ending is printed where this Loopyard was started.
              </.note>

              <a
                id="join-continue"
                href={~p"/join/#{@code}/you"}
                class={[button_class(:primary), "mt-major w-full"]}
              >
                Continue
              </a>
            </div>

            <%!-- 2. A new person: their name, the one time it is asked. --%>
            <form
              :if={@what in [:owner, :person] and @step == :you}
              id="join-person"
              method="post"
              action={~p"/join/#{@code}"}
              class="pt-major"
            >
              <input type="hidden" name="_csrf_token" value={get_csrf_token()} />
              <h1 class="text-title font-semibold">
                {if @what == :owner,
                  do: "What should we call you?",
                  else: "You're invited. What should we call you?"}
              </h1>
              <.note class="pt-near">
                {if @what == :owner,
                  do:
                    "You are the first person here, so this Loopyard is yours: you can invite others and remove them.",
                  else: "Others on #{@server} see this name beside what you type."}
              </.note>
              <div class="space-y-mid pt-major">
                <.alert :if={@error}>{@error}</.alert>
                <.field label="Your name">
                  <.input
                    name="name"
                    value={@name}
                    autocomplete="nickname"
                    maxlength="40"
                    required
                    autofocus
                  />
                </.field>
                <.button type="submit" kind={:primary} class="w-full">Continue</.button>
              </div>
              <.note class="pt-major" small quiet>
                This signs in {@device_name}. No password: this device is remembered, and you can sign it out later.
              </.note>
            </form>

            <%!-- Another device for someone already here: one page, one button. --%>
            <form
              :if={@what == :device and @step == :you}
              id="join-device"
              method="post"
              action={~p"/join/#{@code}"}
            >
              <input type="hidden" name="_csrf_token" value={get_csrf_token()} />
              <input :if={@to} type="hidden" name="to" value={@to} />
              <h1 class="pt-major text-title font-semibold">
                Sign in to {@server} as {@person.name}
              </h1>
              <.note class="pt-mid">This device stays signed in until you sign it out.</.note>
              <.button type="submit" kind={:primary} class="mt-major w-full">Sign in</.button>
              <.note :if={@secure?} small quiet class="pt-major">
                Connected securely. {@server}'s key ends …{@key_tail}, the same as where Loopyard was started.
              </.note>
              <.note small quiet class="pt-near">
                Not {@person.name}? Close this page.
              </.note>
            </form>
          </div>
        </div>
      </div>
    </main>
    """
  end

  attr :server, :string, required: true
  attr :host, :string, required: true
  attr :secure?, :boolean, required: true
  attr :key_tail, :string, required: true

  @doc """
  The server someone has reached, shown as a thing: what it is called, where
  it is, and the end of the key that makes it this one and no other.
  """
  def server_card(assigns) do
    ~H"""
    <div id="join-server" class={["mt-major rounded-xl p-mid", inset_class()]}>
      <div class="flex items-center gap-mid">
        <svg
          class={["h-10 w-10 flex-none", tone_class(:live)]}
          viewBox="0 0 40 40"
          fill="none"
          stroke="currentColor"
          stroke-width="2.2"
          stroke-linecap="round"
          stroke-linejoin="round"
          aria-hidden="true"
        >
          <rect x="6" y="5" width="28" height="17" rx="3" />
          <path d="M20 22v4" />
          <rect x="4" y="26" width="32" height="10" rx="4" />
          <path d="M11 31h.5M15 31h.5M24 31h6" />
        </svg>
        <div class="min-w-0">
          <p class="truncate text-lead font-semibold">{@server}</p>
          <p class={["literal text-meta", quiet_class()]}>{@host}</p>
        </div>
      </div>
      <dl class="mt-mid space-y-near text-meta">
        <div class="flex justify-between gap-mid">
          <dt class={quiet_class()}>Connection</dt>
          <dd class={["font-semibold", @secure? && tone_class(:good)]}>
            {if @secure?, do: "Encrypted", else: "On this computer"}
          </dd>
        </div>
        <div :if={@secure?} class="flex justify-between gap-mid">
          <dt class={quiet_class()}>Its key ends</dt>
          <dd class="literal font-semibold">…{@key_tail}</dd>
        </div>
      </dl>
    </div>
    """
  end

  # What the steps are called, by what the link is for.
  defp step_names(:owner) do
    # A Loopyard that has accounts already has only the person to set up.
    if Loopyard.Accounts.list() == [], do: owner_steps(), else: Enum.take(owner_steps(), 2)
  end

  defp step_names(:person), do: ["Reach the Loopyard", "Your name"]

  @doc """
  The first owner's setup, start to finish. The last two steps are the
  Accounts and New agent pages, which draw the same steps while the
  Loopyard is still new (`setup_steps/1`).
  """
  def owner_steps, do: ["Reach your Loopyard", "Your name", "Claude account", "First agent"]

  # What the list is a list of, by what the link is for.
  defp list_title(:owner, _server), do: "Set up Loopyard"
  defp list_title(:person, server), do: "Join #{server}"

  attr :at, :integer, required: true
  attr :show, :boolean, default: true
  slot :inner_block, required: true

  @doc """
  A page of the app that is one of the first owner's setup steps: the list
  of them beside it on a wide screen, a line above it on a narrow one. With
  `show` false it is the page alone.
  """
  def setup(assigns) do
    ~H"""
    <div class={@show && "md:grid md:grid-cols-[13rem_minmax(0,1fr)] md:gap-apart"}>
      <div :if={@show} id="setup" class="px-mid pb-major">
        <.checklist title="Set up Loopyard" steps={owner_steps()} at={@at} />
      </div>
      <div class="min-w-0">{render_slot(@inner_block)}</div>
    </div>
    """
  end

  attr :title, :string, required: true, doc: "what the steps add up to"
  attr :steps, :list, required: true
  attr :at, :integer, required: true, doc: "the step this page is, from 1"
  attr :compact, :boolean, default: false, doc: "always the one line, never the list"

  @doc """
  Where this page is in the few steps of getting in, as a list that says
  what it is a list of: done, here, to come. On a narrow screen, or
  `compact`, it is one line: the title and which step this is.
  """
  def checklist(assigns) do
    ~H"""
    <nav id="join-steps" aria-label={@title} class="pt-mid">
      <p class={["text-meta", quiet_class(), !@compact && "md:hidden"]}>
        <span class="font-semibold">{@title}</span>
        · step {@at} of {length(@steps)}: {Enum.at(@steps, @at - 1)}
      </p>
      <div :if={!@compact} class="hidden md:block">
        <p class="placard">{@title}</p>
        <ol class="mt-mid space-y-minor">
          <li
            :for={{name, n} <- Enum.with_index(@steps, 1)}
            aria-current={n == @at && "step"}
            class={[
              "flex items-center gap-near py-minor text-body",
              cond do
                n == @at -> "font-semibold"
                n < @at -> quiet_class()
                true -> faint_class()
              end
            ]}
          >
            <span class="min-w-0 flex-1 truncate">{name}</span>
            <svg
              :if={n < @at}
              class={["h-4 w-4 flex-none", tone_class(:good)]}
              viewBox="0 0 20 20"
              fill="currentColor"
              role="img"
              aria-label="done"
            >
              <path
                fill-rule="evenodd"
                clip-rule="evenodd"
                d="M16.7 5.3a1 1 0 0 1 0 1.4l-7.5 7.5a1 1 0 0 1-1.4 0L3.3 9.7a1 1 0 1 1 1.4-1.4l3.8 3.8 6.8-6.8a1 1 0 0 1 1.4 0Z"
              />
            </svg>
          </li>
        </ol>
      </div>
    </nav>
    """
  end

  attr :set_up?, :boolean, required: true

  defp spent(assigns) do
    ~H"""
    <div id="join-spent">
      <h1 class="pt-major text-title font-semibold">This link no longer works</h1>
      <.note class="pt-mid">
        A link lets one person or one device in, once, and then runs out. Either it has been
        used already, or it is too old.
      </.note>

      <%!-- What to do next depends on whether anyone is set up here. --%>
      <div :if={!@set_up?} id="join-spent-new" class="pt-major">
        <h2 class="text-lead font-semibold">Nobody has set this Loopyard up yet</h2>
        <.note class="pt-near">
          The setup link is good for an hour. For a new one, go to the computer Loopyard runs
          on and either start it again, which prints one, or run:
        </.note>
        <.code copy text={Loopyard.CLI.command("open")} class="mt-near" />
      </div>

      <div :if={@set_up?} id="join-spent-set-up" class="space-y-mid pt-major">
        <div>
          <h2 class="text-lead font-semibold">If the link was for you</h2>
          <.note class="pt-near">
            Ask whoever sent it for a new one. Or ask to be allowed by someone already signed
            in:
          </.note>
          <a href={~p"/welcome"} class={[button_class(:primary), "mt-mid"]}>Ask to be allowed</a>
        </div>
        <div>
          <h2 class="text-lead font-semibold">If you did not use it</h2>
          <.note class="pt-near">
            Someone else may have opened it first. Tell the owner: they can see every person
            and device on the People page and remove any they do not know.
          </.note>
        </div>
        <div>
          <h2 class="text-lead font-semibold">If this is your own Loopyard</h2>
          <.note class="pt-near">
            On the computer it runs on, this prints a link that signs you in:
          </.note>
          <.code copy text={Loopyard.CLI.command("open")} class="mt-near" />
        </div>
      </div>
    </div>
    """
  end
end
