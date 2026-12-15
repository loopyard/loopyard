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

  @doc """
  Signed into this page when it is served (`live_session :welcome`): which
  page it is, the same each time its connection comes back, and another
  for every page served. A request is resumed by its own page, never by
  another one holding the same session (`Loopyard.Pairing.resume/3`).
  """
  def page_session(_conn),
    do: %{"page" => Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false)}

  @impl true
  def mount(params, session, socket) do
    # Sent here after being signed out, not arriving for the first time.
    socket =
      assign(socket,
        signed_out: params["signed_out"] == "1" and People.any?(),
        asked?: params["ask"] != nil,
        app: false,
        # The app's own screens this page can ask for (`Flow.server/1`).
        screens: nil,
        open: nil,
        paired: nil,
        info: nil,
        relayed?: false,
        lost?: false,
        ticket: nil,
        page: nil,
        refused: nil,
        here?: LoopyardWeb.Remote.here?(socket)
      )

    cond do
      # The public demo has nobody to ask: its front door lets visitors in.
      People.authenticate(session["device"]) ||
          (Loopyard.Demo.open?() and not LoopyardWeb.Remote.browser?(socket)) ->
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
        relayed? = LoopyardWeb.Remote.relayed?(socket)

        # Counted as the relay's only when it came in by the relay's door:
        # naming the relay's address from the network gets no place apart.
        ip =
          case {LoopyardWeb.Remote.by_relay?(socket), get_connect_info(socket, :peer_data)} do
            {true, _} -> "relay"
            {_, %{address: address}} -> address |> :inet.ntoa() |> to_string()
            _ -> nil
          end

        app? = LoopyardWeb.Shell.app?(socket)
        info = %{name: name, kind: kind, ip: ip, via: if(app?, do: :app)}

        socket =
          assign(socket,
            page_title: "Connect",
            info: info,
            relayed?: relayed?,
            lost?: session["lost_pass"] == true,
            app: app?,
            screens: LoopyardWeb.Shell.screens(socket),
            ticket: session["waiting"],
            page: session["page"]
          )

        # This device already asked, and its page went away (locked, a
        # network change, another tab): the same request, the same code,
        # and an Allow that came meanwhile signs it in now.
        case Pairing.resume(session["waiting"], session["page"], self()) do
          {:waiting, digits, asked} ->
            # Its card on Add a device went with its old page: put back,
            # wherever it was shown (by the link it came by, or to the app's).
            linked? = ask(digits, asked)
            app(app? and not linked?, digits, asked)

            {:ok,
             assign(socket,
               state: :waiting,
               digits: digits,
               asked?: linked?,
               app: app? and not linked?
             )}

          {:paired, code, digits} ->
            {:ok, assign(socket, state: :waiting, digits: digits, paired: code)}

          # Opened from Add a device, which is already waiting for it: the
          # code is asked for at once. Anything else asks when the person
          # presses Connect, so arriving here tells nobody anything.
          :none ->
            if params["ask"],
              do: {:ok, connect(socket, params["ask"])},
              else: {:ok, assign(socket, state: :ready, digits: nil)}
        end

      true ->
        {:ok,
         assign(socket,
           page_title: "Connect",
           state: :ready,
           digits: nil,
           relayed?: false,
           lost?: session["lost_pass"] == true
         )}
    end
  end

  @impl true
  def handle_event("connect", _params, %{assigns: %{state: :ready, info: _}} = socket),
    do: {:noreply, connect(socket, nil)}

  def handle_event("connect", _params, socket), do: {:noreply, socket}

  # Anything else a page can send: nothing happens.
  def handle_event(_event, _params, socket), do: {:noreply, socket}

  # Ask for a code: shown here, and beside Allow on Add a device. By
  # Add a device's own link (`ask`) that page is told; from the app, every
  # Add a device page open is.
  defp connect(socket, ask) do
    %{info: info, app: app?} = socket.assigns

    # Asked by someone's Add a device link: theirs, wherever they look.
    info =
      case asker(ask) do
        nil -> info
        person_id -> Map.put(info, :for, person_id)
      end

    case Pairing.request(self(), info, socket.assigns.ticket, socket.assigns.page) do
      {:ok, digits} ->
        linked? = ask(digits, info)
        app(app? and not linked?, digits, info)

        assign(socket,
          state: :waiting,
          digits: digits,
          asked?: linked?,
          # By a link, there is a screen showing it to go back to.
          app: app? and not linked?
        )

      :busy ->
        assign(socket, state: :busy, digits: nil)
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

  # Whose Add a device link this page was opened by, if one still asks.
  defp asker(code) when is_binary(code) do
    case Loopyard.Links.peek(code) do
      {:ok, %{"kind" => "ask", "person_id" => person_id}} -> person_id
      _ -> nil
    end
  end

  defp asker(_code), do: nil

  # Shown on every Add a device page of the person whose link it came by,
  # including one opened, or come back, after it asked.
  defp ask(digits, %{for: person_id} = info) do
    Loopyard.broadcast(LoopyardWeb.Asking.topic(person_id), {:asking, digits, info, self()})
    true
  end

  defp ask(_digits, _info), do: false

  # The Loopyard app keeps only an address from the link it opened, so it
  # arrives with no link to ask by. Add a device, open on a signed-in
  # device, is told instead, and shows this code beside Allow.
  defp app(true, digits, info) do
    Loopyard.broadcast(LoopyardWeb.Asking.topic(), {:asking, digits, info, self()})
    true
  end

  defp app(false, _digits, _info), do: false

  @impl true
  # Allowed, by someone signed in who saw this device and its code: it
  # signs in at once, by the one-time link it was given.
  def handle_info({:paired, code}, socket), do: {:noreply, assign(socket, paired: code)}

  def handle_info({:refused, why}, socket),
    do: {:noreply, assign(socket, state: :refused, refused: why, digits: nil)}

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
        <Flow.head :if={@refused == :other_allowed} title="Another device was allowed">
          <p>
            Someone signed in allowed a different device just now, and every other request was closed with it. Nothing was changed here.
          </p>
          <p>If this device should be allowed too, ask again.</p>
        </Flow.head>
        <Flow.head :if={@refused != :other_allowed} title="This device was not allowed">
          <p>
            Someone signed in looked at this request and chose not to allow it. Nothing was changed.
          </p>
          <p>
            If that was a mistake, ask again, and check the new code against this screen before allowing it.
          </p>
        </Flow.head>
        <a href={~p"/welcome"} class={[button_class(:primary), "mt-major w-full"]}>Ask again</a>
      </div>

      <%!-- Not known here yet: where it is connecting, then Connect, which
      asks for a code to compare on a device already signed in. --%>
      <div :if={@state in [:ready, :waiting]} id="welcome-connect">
        <Flow.head
          :if={@signed_out}
          id="welcome-signed-out"
          title={"This #{thing(@info)} was signed out"}
        >
          <p>Nothing was lost. Someone signed it out, or its data was cleared.</p>
        </Flow.head>
        <Flow.head :if={!@signed_out} title={"Connect this #{thing(@info)}"} />

        <Flow.server
          id="welcome-where"
          host={@host}
          way={
            cond do
              @relayed? -> :relay
              @here? -> :here
              true -> :direct
            end
          }
          key_tail={Loopyard.ServerKey.tail()}
          connection={@screens && @screens.connection}
          servers={@screens && @screens.servers}
          class="mt-major"
        />

        <Flow.problem
          :if={@lost?}
          id="welcome-lost"
          title="This app was allowed here before"
          class="mt-mid"
        >
          <p>
            It arrived without its saved sign-in, so it needs allowing once more. Nothing on your Loopyard was removed.
          </p>
        </Flow.problem>

        <%!-- Before Connect: what is about to happen. --%>
        <div :if={@state == :ready} id="welcome-ready">
          <p class="pt-major text-body">
            Press Connect, then allow this {thing(@info)} on a device that's already signed in. You do this once.
          </p>
          <button
            id="welcome-start"
            type="button"
            phx-click="connect"
            class={[button_class(:primary), "mt-major w-full"]}
          >
            Connect
          </button>
        </div>

        <%!-- After: the code, large, and the one thing to do with it. --%>
        <div :if={@state == :waiting} id="welcome-waiting" class="pt-major">
          <Flow.code id="welcome-digits" digits={@digits} />
          <p :if={!@asked? and !@app} class="pt-major text-body">
            On a device that's signed in, open <strong class="font-semibold">Add a device</strong>. This {thing(
              @info
            )} shows up there with the same code. Check it matches, then press <strong class="font-semibold">Allow</strong>.
          </p>
          <p :if={@app} id="welcome-how" class="pt-major text-body">
            On a device that's signed in, tap
            <strong class="font-semibold">“{short(@info)} is asking to connect”</strong>
            at the top of Loopyard, then <strong class="font-semibold">Allow</strong>.
          </p>
          <p :if={@asked? and !@app} class="pt-major text-body">
            Back on <strong class="font-semibold">Add a device</strong>, where you scanned the code, this {thing(
              @info
            )} shows up with the same code. Check it matches, then press <strong class="font-semibold">Allow</strong>.
          </p>
          <p class={["pt-mid text-body", quiet_class()]}>
            {if @paired, do: "Allowed. Signing in…", else: "It signs in by itself once it's allowed."}
          </p>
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

        <%!-- On the computer Loopyard runs on: a command does it in one go. --%>
        <div :if={@here?} id="welcome-here" class="pt-apart">
          <p class={["text-body", quiet_class()]}>
            Or, since this is the computer Loopyard runs on, paste this into Terminal. It opens Loopyard here, signed in.
          </p>
          <.code copy text={Loopyard.CLI.command("open")} class="mt-mid" />
        </div>

        <a
          href={~p"/welcome/trouble"}
          id="welcome-trouble"
          class={[
            "mt-apart block text-center text-body underline-offset-4 hover:underline",
            quiet_class()
          ]}
        >
          Trouble connecting?
        </a>
      </div>
    </Flow.page>
    """
  end

  # What a device that is signed in calls this one where it says it is
  # asking (`UI.Rail.rail_asking/1`).
  defp short(%{name: name}), do: String.replace_prefix(name, "Loopyard app on ", "")

  # What this device is, as the page talks about it.
  defp thing(%{kind: kind}) when kind in ["phone", "tablet", "computer"], do: kind
  defp thing(_info), do: "device"
end
