defmodule LoopyardWeb.WelcomeLive do
  @moduledoc """
  Where a device that is not signed in lands.

  On a Loopyard nobody has set up, it says how: the link the server printed
  when it started. Otherwise it says the one thing to do, for where it was
  opened. On the computer Loopyard runs on, that is a command whose link
  signs this browser in. Anywhere else, it is a six-digit code
  (`Loopyard.Pairing`) to type on a device that is signed in, which then
  sends this page on to a one-time link that signs it in.

  Nothing here lets anyone in by itself, and nothing can be typed into it.
  It does not say what this Loopyard is called: whoever reads it has not
  been let in.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Pairing, People}
  alias LoopyardWeb.Asking

  @impl true
  def mount(params, session, socket) do
    # Sent here after being signed out, not arriving for the first time.
    socket =
      assign(socket,
        signed_out: params["signed_out"] == "1" and People.any?(),
        asked?: params["ask"] != nil,
        app?: false,
        open: nil,
        paired: nil
      )

    cond do
      People.authenticate(session["device"]) ->
        {:ok, redirect(socket, to: ~p"/")}

      not People.any?() ->
        {:ok, assign(socket, page_title: "Loopyard", state: :new, digits: nil, asked?: false)}

      # A browser at the relay's address: it cannot check this server's
      # key, so whoever is between it and here could read what it is let
      # into. It is told to use the app, and nobody is asked anything.
      LoopyardWeb.Remote.browser?(socket) ->
        {:ok,
         assign(socket,
           page_title: "Loopyard",
           state: :browser,
           digits: nil,
           asked?: false,
           open: open_link(get_connect_info(socket, :uri))
         )}

      connected?(socket) ->
        {name, kind} = People.describe(get_connect_info(socket, :user_agent))

        # Through the relay it is handed over on this machine: its own
        # address would say "this computer", so that is said instead.
        ip =
          case {LoopyardWeb.Remote.relayed?(socket), get_connect_info(socket, :peer_data)} do
            {true, _} -> "relay"
            {_, %{address: address}} -> address |> :inet.ntoa() |> to_string()
            _ -> nil
          end

        app? = LoopyardWeb.Shell.app?(socket)
        info = %{name: name, kind: kind, ip: ip, via: if(app?, do: :app)}

        case Pairing.request(self(), info) do
          {:ok, digits} ->
            # Opened from Add a device: that page is told this code, and
            # shows it beside Allow. Neither the link nor the app's
            # arriving lets anyone in by itself.
            linked? = ask(params["ask"], digits, info)
            asked? = linked? or app(app?, digits, info)

            {:ok,
             assign(socket,
               page_title: "Sign in",
               state: :waiting,
               digits: digits,
               asked?: asked?,
               # By a link, there is a screen showing it to go back to.
               app?: app? and not linked?
             )}

          :busy ->
            {:ok, assign(socket, page_title: "Sign in", state: :busy, digits: nil)}
        end

      true ->
        {:ok, assign(socket, page_title: "Sign in", state: :waiting, digits: nil)}
    end
  end

  # Where this page was reached, for showing the server: its address, and
  # whether the way here was encrypted.
  @impl true
  def handle_params(_params, uri, socket) do
    uri = URI.parse(uri)
    port = if uri.port in [80, 443], do: "", else: ":#{uri.port}"

    {:noreply,
     assign(socket,
       here?: Loopyard.Connect.loopback?("#{uri.scheme}://#{uri.host}"),
       host: "#{uri.host}#{port}"
     )}
  end

  # The link that opens this address in the app: the address and nothing
  # else. This page was reached past a certificate warning, so it is not a
  # place a key can be given from: whoever stood between could give their
  # own. An app that already knows this Loopyard's key goes straight in;
  # one that does not says where to get it (Add a device).
  defp open_link(%URI{scheme: scheme, host: host, port: port}) do
    port = if port in [80, 443, nil], do: "", else: ":#{port}"
    "loopyard://open?url=" <> URI.encode_www_form("#{scheme}://#{host}#{port}/")
  end

  defp open_link(_uri), do: nil

  defp ask(code, digits, info) when is_binary(code) do
    case Loopyard.Links.peek(code) do
      {:ok, %{"kind" => "ask"}} ->
        Loopyard.broadcast(
          LoopyardWeb.JoinController.topic(code),
          {:asking, digits, info, self()}
        )

        true

      _ ->
        false
    end
  end

  defp ask(_code, _digits, _info), do: false

  # The Loopyard app keeps only an address from the link it opened, so it
  # arrives with no link to ask by. Add a device, open on a signed-in
  # device, is told instead, and shows this code beside Allow.
  defp app(true, digits, info) do
    Loopyard.broadcast(LoopyardWeb.Asking.topic(), {:asking, digits, info, self()})
    true
  end

  defp app(false, _digits, _info), do: false

  @impl true
  # Asked for from Add a device, where the person already said who this
  # is: allowed, it signs in at once. Otherwise straight to who it is
  # being let in as.
  def handle_info({:paired, code}, %{assigns: %{asked?: true}} = socket),
    do: {:noreply, assign(socket, paired: code)}

  def handle_info({:paired, code}, socket),
    do: {:noreply, redirect(socket, to: ~p"/join/#{code}/you")}

  def handle_info(:refused, socket), do: {:noreply, assign(socket, state: :refused, digits: nil)}
  def handle_info(:expired, socket), do: {:noreply, assign(socket, state: :expired, digits: nil)}

  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <Flow.page>
      <div :if={@state == :new} id="welcome-new">
        <Flow.head title="This Loopyard is new">
          <p>
            Open the setup link it printed when it started. Whoever opens it first becomes its owner.
          </p>
        </Flow.head>
        <.note class="pt-major" small quiet>
          Lost the link? Run this on the computer Loopyard runs on:
        </.note>
        <.code copy text={Loopyard.CLI.command("open")} class="mt-near" />
      </div>

      <div :if={@state == :browser} id="welcome-browser">
        <Flow.head title="Open this in the Loopyard app">
          <p>
            This address works only in the Loopyard app. The app checks what it is talking to; a browser can't, so nobody can sign in from here.
          </p>
        </Flow.head>

        <div class="flex flex-wrap gap-mid pt-major">
          <a :if={@open} id="welcome-open" href={@open} class={button_class(:primary)}>
            Open in the Loopyard app
          </a>
          <a
            id="welcome-get"
            href="https://loopyard.ai/apps"
            target="_blank"
            rel="noopener"
            class={button_class(:plain)}
          >
            Get the app
          </a>
        </div>

        <div :if={@open} class="flex items-center gap-major pt-major">
          <Flow.qr
            id="welcome-open-qr"
            link={@open}
            label="QR code that opens this address in the Loopyard app"
            class="w-28"
          />
          <p class={["min-w-0 text-body", quiet_class()]}>
            On a phone or tablet, point its camera here to open it in the app there.
          </p>
        </div>

        <p class={["pt-major text-body", quiet_class()]}>
          The first time a device opens this Loopyard, the app asks for a code from <strong class="font-semibold">Add a device</strong>, on a device where you're already signed in. That is how it knows this Loopyard is really yours.
        </p>
        <.note class="pt-major" small quiet>
          Not yours? There is nothing here for you. You can close this page.
        </.note>
      </div>

      <div :if={@state == :busy} id="welcome-busy">
        <Flow.head title="Too many devices are waiting">
          <p>
            This Loopyard lets only so many devices wait to be allowed at once, and that many are waiting now. Nothing is wrong with this device.
          </p>
        </Flow.head>
        <a href={~p"/welcome"} class={[button_class(:primary), "mt-major w-full"]}>Try again</a>
        <.note class="pt-mid" small quiet>Were you sent a link? Open that instead.</.note>
      </div>

      <div :if={@state == :expired} id="welcome-expired">
        <Flow.head title="That code ran out">
          <p>
            A code works for five minutes. Nobody allowed this device in that time, and nothing was changed.
          </p>
        </Flow.head>
        <a href={~p"/welcome"} class={[button_class(:primary), "mt-major w-full"]}>Get a new code</a>
      </div>

      <div :if={@state == :refused} id="welcome-refused">
        <Flow.head title="This device was not allowed">
          <p>
            Someone signed in looked at this request and chose not to allow it. Nothing was changed.
          </p>
          <p>
            If that was a mistake, ask again, and check the new code against this screen before allowing it.
          </p>
        </Flow.head>
        <a href={~p"/welcome"} class={[button_class(:primary), "mt-major w-full"]}>Ask again</a>
      </div>

      <%!-- Asked for from Add a device, by its link or by the app: it is
      allowed on the screen showing that page, so that is the one thing said. --%>
      <div :if={@state == :waiting and @asked?} id="welcome-asked">
        <Flow.head title="Now allow this device">
          <p :if={!@app?}>
            Go back to the screen that showed you the code to scan. Type the six digits below there, then press
            <strong>Allow</strong>
            there.
          </p>
          <p :if={@app?}>
            On a device where you're already signed in, open <strong>Add a device</strong>. Type the six digits below there, then press
            <strong>Allow</strong>
            there.
          </p>
        </Flow.head>
        <.digits digits={@digits} />
        <.note class="pt-near" small quiet>This device signs in by itself once it's allowed.</.note>
        <%!-- Allowed: the one-time link this page was given is used at once. --%>
        <form
          :if={@paired}
          id="welcome-paired"
          method="post"
          action={~p"/join/#{@paired}"}
          phx-trigger-action
        >
          <input type="hidden" name="_csrf_token" value={Phoenix.Controller.get_csrf_token()} />
        </form>
      </div>

      <div :if={@state == :waiting and !@asked?} id="welcome-code">
        <Flow.head :if={@signed_out} id="welcome-signed-out" title="This browser was signed out">
          <p>
            Nothing was lost. Someone may have signed it out on the People page, or this browser's data was cleared. To sign in again:
          </p>
        </Flow.head>
        <Flow.head :if={!@signed_out} title="Sign in to Loopyard" />

        <%!-- On the computer Loopyard runs on: the command, as it is to be pasted. --%>
        <div :if={@here?} id="welcome-here" class="pt-major">
          <p class="text-body">
            You're on the computer Loopyard runs on. Paste this into Terminal. It opens Loopyard here, signed in.
          </p>
          <.code copy text={Loopyard.CLI.command("open")} class="mt-mid" />
        </div>

        <%!-- The code: for someone signed in on another device to type. --%>
        <div id="welcome-allow" class={if(@here?, do: "pt-apart", else: "pt-major")}>
          <p class="text-body">
            {if @here?,
              do: "Or, on a device where you're signed in,",
              else: "On a device where you're signed in,"} open <strong>Add a device</strong>, choose <strong>Enter a code</strong>, and type this one:
          </p>
          <.digits digits={@digits} />
          <.note class="pt-near" small quiet>This device signs in by itself once it's allowed.</.note>
        </div>

        <.note :if={!@here?} class="pt-apart" small quiet>
          Were you sent a link? Open that instead. Someone else's Loopyard? Read them the code.
        </.note>
      </div>
    </Flow.page>
    """
  end

  attr :digits, :string, default: nil

  # The code this device shows, large, to be checked against another screen.
  defp digits(assigns) do
    ~H"""
    <p
      id="welcome-digits"
      class="literal pt-major text-hero font-semibold tracking-[0.15em]"
      aria-label={@digits && "Code " <> Asking.spaced(@digits)}
    >
      {if @digits, do: Asking.spaced(@digits), else: "··· ···"}
    </p>
    """
  end
end
