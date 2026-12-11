defmodule LoopyardWeb.AddDeviceLive do
  @moduledoc """
  Adding a device: the one page for it, whatever the device is and
  wherever it is. Three ways, the same three moves each: get the other
  device to this Loopyard, have it show a code, allow it here.

  - **The Loopyard app.** A connect link (`Loopyard.Connect`) as a code to
    scan or a link to send. It carries this Loopyard's address and key, so
    the app knows what it is talking to: through the relay when remote
    access is on, and on this network otherwise. The app keeps only the
    address, so its asking is heard on `LoopyardWeb.Asking.topic/0`.
  - **A web browser**, on the same network. A link that only asks
    (`Loopyard.Links`, kind "ask"), by way of the page that explains the
    browser's certificate warning before it comes. Each step is ticked off
    when it really happens (`LoopyardWeb.JoinController.topic/1`).
  - **A code**, typed here, for a device already showing one.

  No link lets anyone in. Whatever arrives only shows a code, and is in
  once the person here checks that code against the device in their hand
  and presses Allow. Someone else who scans shows up here too, as another
  device asking, with a different code.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Connect, Links, Pairing}
  alias LoopyardWeb.{Asking, JoinController}

  @ttl 10 * 60_000

  @impl true
  def mount(_params, _session, socket) do
    socket =
      assign(socket,
        page_title: "Add a device",
        name: Flow.name(),
        app?: LoopyardWeb.Shell.app?(socket),
        with: :app,
        code: nil,
        at: nil,
        app_at: nil,
        remote?: false,
        opened: nil,
        asking: [],
        already: nil,
        guided: nil,
        wrong: nil,
        used: nil,
        expired: false
      )

    # Apps that asked before this page was opened are waiting still.
    socket =
      if connected?(socket) do
        Loopyard.subscribe(Asking.topic())
        Loopyard.Remote.subscribe()

        Enum.reduce(Pairing.from_app(), socket, fn {digits, info, pid}, socket ->
          listed(socket, digits, info, pid)
        end)
      else
        socket
      end

    {:ok, socket}
  end

  @impl true
  def handle_params(params, uri, socket) do
    %URI{scheme: scheme, host: host, port: port} = URI.parse(uri)
    here = "#{scheme}://#{host}:#{port}"

    socket =
      socket
      |> assign(here: here, relayed?: Loopyard.Remote.relayed?(host))
      |> assign(
        with:
          case params["with"] do
            "browser" -> :browser
            "code" -> :code
            _ -> :app
          end
      )
      |> reach()

    # The link is made once the page is live, so a preview spends nothing.
    socket = if connected?(socket) and socket.assigns.code == nil, do: fresh(socket), else: socket

    {:noreply, socket}
  end

  # Where another device finds this Loopyard. Not chosen on the page: a
  # choice of addresses is a question nobody can answer.
  #
  # A browser: the address this page was opened at if another device
  # reaches it too, else the first of this computer's own (Wi-Fi before
  # Tailscale). The app: through the relay when remote access is on, since
  # that works on every network, and the same as a browser otherwise.
  defp reach(socket) do
    here = socket.assigns.here
    network = Enum.map(Connect.browser_addresses(), &elem(&1, 0))

    at =
      cond do
        here in network -> here
        network != [] -> hd(network)
        not Connect.loopback?(here) and not socket.assigns.relayed? -> here
        true -> nil
      end

    remote = Loopyard.Remote.origin()
    secure = at && String.starts_with?(at, "https://") && at
    assign(socket, at: at, app_at: remote || secure || nil, remote?: remote != nil)
  end

  # A new asking link, good for ten minutes, and said to have run out then.
  defp fresh(socket) do
    code = Links.mint("ask", %{person_id: socket.assigns.person.id}, @ttl)
    Loopyard.subscribe(JoinController.topic(code))
    Process.send_after(self(), {:ran_out, code}, @ttl)
    assign(socket, code: code, expired: false, opened: nil, guided: nil)
  end

  defp listed(socket, digits, info, pid) do
    if pid, do: Process.monitor(pid)
    entry = Map.merge(info, %{digits: digits, pid: pid})
    rest = Enum.reject(socket.assigns.asking, &(&1.digits == digits))
    assign(socket, asking: rest ++ [entry])
  end

  @impl true
  def handle_info({:link, :opened, name}, socket), do: {:noreply, assign(socket, opened: name)}
  def handle_info({:link, :guided, name}, socket), do: {:noreply, assign(socket, guided: name)}

  def handle_info({:link, :already, name, as}, socket),
    do: {:noreply, assign(socket, used: name, already: as)}

  # A device is showing a code and waiting: one that opened this page's
  # link, or the app. It is listed until it is answered or its page closes.
  def handle_info({:asking, digits, info, pid}, socket),
    do: {:noreply, listed(socket, digits, info, pid)}

  def handle_info({:DOWN, _ref, :process, pid, _reason}, socket),
    do: {:noreply, assign(socket, asking: Enum.reject(socket.assigns.asking, &(&1.pid == pid)))}

  # Ten minutes on, the link no longer works. Said, with the way on, unless
  # a device is already through it.
  def handle_info({:ran_out, code}, %{assigns: %{code: code, used: nil}} = socket),
    do: {:noreply, assign(socket, expired: true)}

  # Remote access went on or off: the app's address is another now.
  def handle_info({:remote, _status}, socket), do: {:noreply, reach(socket)}
  def handle_info(:remote, socket), do: {:noreply, reach(socket)}

  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def handle_event("with", %{"with" => with}, socket) when with in ~w(app browser code),
    do: {:noreply, push_patch(socket, to: ~p"/people/devices/new?#{[with: with]}", replace: true)}

  # Another code, after the last ran out, or another device after one is in.
  def handle_event("again", _params, socket) do
    {:noreply, socket |> assign(used: nil, already: nil, wrong: nil) |> fresh()}
  end

  def handle_event("allow", %{"digits" => digits}, socket) do
    case Enum.find(socket.assigns.asking, &(&1.digits == digits)) do
      nil ->
        {:noreply, socket}

      entry ->
        Pairing.allow(digits, socket.assigns.person)
        # One device at a time: the link stops asking once one is let in,
        # and anything else waiting is turned away, to ask again if it is
        # wanted. A stranger's request never outlives the one allowed.
        Links.cancel(socket.assigns.code)
        for other <- socket.assigns.asking, other.digits != digits, do: Pairing.refuse(other.digits)
        {:noreply, assign(socket, used: entry.name, asking: [])}
    end
  end

  # A device already on its sign-in page shows a code, typed here. What is
  # asking is shown before anything is allowed.
  def handle_event("check", %{"digits" => digits}, socket) do
    clean = String.replace(digits, ~r/\D/, "")

    case Pairing.waiting(clean) do
      nil ->
        {:noreply,
         assign(socket,
           wrong: "No device is showing that code. Check the six digits on its screen and try again."
         )}

      info ->
        {:noreply, socket |> listed(clean, info, nil) |> assign(wrong: nil)}
    end
  end

  def handle_event("deny", %{"digits" => digits}, socket) do
    Pairing.refuse(digits)
    {:noreply, assign(socket, asking: Enum.reject(socket.assigns.asking, &(&1.digits == digits)))}
  end

  defp direct(at, code), do: at <> "/join/" <> code

  # Over https to another machine the browser warns first, so the link goes
  # by way of the guide that shows the warnings and their buttons.
  defp warns?(nil), do: false
  defp warns?(at), do: String.starts_with?(at, "https://") and not Connect.loopback?(at)

  # The guide is this server's own page over plain http, where a browser
  # does not warn (`LoopyardWeb.Guide`). The code in it only asks, so it
  # crossing the network in the clear lets nobody in.
  defp link(at, code) do
    port = LoopyardWeb.Guide.port()

    cond do
      not warns?(at) -> direct(at, code)
      port -> "http://#{URI.parse(at).host |> bracket()}:#{port}/add/#{code}"
      true -> Connect.guide(direct(at, code))
    end
  end

  defp bracket(host), do: if(String.contains?(host, ":"), do: "[#{host}]", else: host)

  # Which step is happening now, from 1, as far as this page is told. A
  # browser's link says when it is opened, which is after any warning; the
  # app says nothing until it is showing its code.
  defp now(%{with: :browser} = assigns) do
    last = if warns?(assigns.at), do: 3, else: 2

    cond do
      assigns.used -> last + 1
      assigns.opened || assigns.asking != [] -> last
      assigns.guided -> 2
      true -> 1
    end
  end

  defp now(%{with: :app} = assigns) do
    cond do
      assigns.used -> 4
      assigns.opened || assigns.asking != [] -> 3
      true -> nil
    end
  end

  defp now(_assigns), do: nil

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        now: now(assigns),
        warns?: warns?(assigns.at),
        # The app starts at this page's own asking link, so its asking is
        # tied to this page like a browser's.
        app_link:
          assigns.app_at &&
            Connect.link(assigns.app_at, assigns.name, assigns.code && "/join/" <> assigns.code),
        browser_link: assigns.at && assigns.code && link(assigns.at, assigns.code),
        spent?: assigns.used != nil or assigns.expired
      )

    ~H"""
    <.shell
      active={:people}
      socket={@socket}
      me={assigns[:me]}
      flash={@flash}
      title="Add a device"
      back={~p"/people/me"}
      back_label={@person.name}
      centered
    >
      <:sub>
        Sign in to {@name} on another phone, tablet or computer, as {@person.name}.
      </:sub>

      <div class="max-w-2xl px-3">
        <.segmented
          label="How the other device will use Loopyard"
          event="with"
          name="with"
          value={to_string(@with)}
          options={[{"app", "Loopyard app"}, {"browser", "Web browser"}, {"code", "Enter a code"}]}
        />
        <p id="add-way" class={["pt-3 text-body", quiet_class()]}>
          {case @with do
            :app ->
              "For iPhone, iPad and Mac. " <>
                if(@remote?,
                  do: "It reaches #{@name} from any network.",
                  else: "It checks that it is really talking to #{@name}."
                )

            :browser ->
              "For any device on the same network as #{@name}. Nothing to install."

            :code ->
              "For a device that is already showing six digits on Loopyard's sign-in page."
          end}
        </p>

        <div class="pt-10">
          <%!-- The app. --%>
          <div :if={@with == :app}>
            <.unreachable :if={!@app_link} name={@name} app />
            <Flow.steps :if={@app_link} id="add-steps">
              <Flow.step n={1} now={@now} title="Get the Loopyard app on the other device">
                <a
                  href="https://loopyard.ai/apps"
                  target="_blank"
                  rel="noopener"
                  class={[button_class(:plain), "mt-2"]}
                >
                  Get the app
                </a>
                <p class="pt-3">Already has it? Go on to step 2.</p>
              </Flow.step>
              <Flow.step n={2} now={@now} title={"Open #{@name} in the app"}>
                <Flow.handoff
                  id="add-app"
                  link={@app_link}
                  label={"QR code that opens #{@name} in the Loopyard app"}
                  spent={@used != nil}
                  open={!@app? && "Open in the app on this device"}
                >
                  <:phone>
                    Point its camera at this code and tap the link it shows. Or, in the app, choose
                    Scan QR Code.
                  </:phone>
                  <:computer>
                    Copy the link, send it to that computer (Messages, AirDrop or email), and open it
                    there. If it arrives as plain text, paste it into Safari's address bar.
                  </:computer>
                </Flow.handoff>
                <Flow.problem :if={@expired && !@used} id="add-expired" title="That code is ten minutes old">
                  <p>It still opens {@name} in the app, but a fresh one is quicker to allow.</p>
                  <.button kind={:primary} phx-click="again">Show a new code</.button>
                </Flow.problem>
                <p id="add-key" class="pt-6">
                  The app asks before it connects. Check the key it shows ends
                  <span class="literal font-semibold text-neutral-900 dark:text-white">…{LoopyardWeb.JoinHTML.key_tail()}</span>, then choose Connect.
                </p>
                <p :if={!@remote?} id="add-local" class="pt-3">
                  This works on the same network as {@name}. To use the app from anywhere,
                  <.text_link navigate={~p"/remote"}>turn on remote access</.text_link>
                  first.
                </p>
              </Flow.step>
              <Flow.step n={3} now={@now} title="Allow it here">
                The app shows six digits. They appear here too: check they match, then press Allow.
                <p :if={@opened && @asking == [] && !@used} id="add-opened" class="pt-3 font-semibold">
                  Opened on {@opened}. Waiting for its code…
                </p>
                <Asking.cards entries={@asking} />
              </Flow.step>
            </Flow.steps>
          </div>

          <%!-- A browser. --%>
          <div :if={@with == :browser}>
            <.unreachable :if={!@at} name={@name} />
            <Flow.steps :if={@at} id="add-steps">
              <Flow.step n={1} now={@now} title="Open the link on the other device">
                <Flow.handoff
                  id="made"
                  link={@browser_link}
                  label="QR code of the sign-in link"
                  spent={@spent?}
                >
                  <:phone>Point its camera at this code and tap the link it shows.</:phone>
                  <:computer>
                    Copy the link, send it to that computer (Messages, AirDrop or email), and open it
                    in a browser there.
                  </:computer>
                </Flow.handoff>
                <p :if={!@spent?} class="pt-6">
                  The link signs nobody in by itself: you allow the device in step {if @warns?,
                    do: 3,
                    else: 2}. It works for ten minutes.
                </p>
                <Flow.problem :if={@expired && !@used} id="add-expired" title="That link ran out">
                  <p>It worked for ten minutes, so nobody can use an old one. Nothing is wrong.</p>
                  <.button kind={:primary} phx-click="again">Show a new code</.button>
                </Flow.problem>
              </Flow.step>
              <Flow.step :if={@warns?} n={2} now={@now} title="Get past the browser's warning">
                The other device first shows a page from {@name} that explains it: {@name} made its
                own certificate, which no browser knows, so the browser warns. The connection is
                still encrypted.
                <p :if={@guided && !@opened && !@used} id="add-guided" class="pt-3 font-semibold">
                  {@guided} is on this step now.
                </p>
              </Flow.step>
              <Flow.step n={if @warns?, do: 3, else: 2} now={@now} title="Allow it here">
                The other device shows six digits. They appear here too: check they match, then
                press Allow.
                <p :if={@opened && @asking == [] && !@used} id="add-opened" class="pt-3 font-semibold">
                  Opened on {@opened}. Waiting for its code…
                </p>
                <Asking.cards entries={@asking} />
              </Flow.step>
            </Flow.steps>
          </div>

          <%!-- A code, for a device already showing one. --%>
          <div :if={@with == :code}>
            <form :if={!@used} id="check" phx-submit="check">
              <.field label="The six digits on the other device">
                <div class="flex items-end gap-3">
                  <.input
                    name="digits"
                    inputmode="numeric"
                    autocomplete="off"
                    maxlength="7"
                    placeholder="000 000"
                    aria-label="Code"
                  />
                  <.button type="submit" kind={:primary}>Find it</.button>
                </div>
              </.field>
              <.alert :if={@wrong} class="mt-3">{@wrong}</.alert>
              <p class={["pt-3 text-meta", quiet_class()]}>
                You see what is asking, and from where, before anything is allowed.
              </p>
            </form>
            <Asking.cards entries={@asking} />
          </div>

          <%!-- Where it ends: what happened, and the ways on. --%>
          <div :if={@used} id="add-done" class={["mt-10", @with != :code && "pl-12"]}>
            <p :if={!@already} class={["text-lead font-semibold", tone_class(:good)]}>
              {@used} is signed in as {@person.name}.
            </p>
            <p :if={@already} class="text-lead font-semibold">
              {@used} was already signed in as {@already}.
            </p>
            <.note :if={@already && @already != @person.name} class="pt-2">
              To use it as {@person.name}, sign out on it first, then add it again.
            </.note>
            <div class="flex flex-wrap gap-3 pt-5">
              <.link navigate={~p"/people/me"} class={button_class(:primary)}>Done</.link>
              <.button phx-click="again">Add another device</.button>
            </div>
          </div>
        </div>
      </div>
    </.shell>
    """
  end

  attr :name, :string, required: true
  attr :app, :boolean, default: false

  # No other device can reach this Loopyard: why, and the two ways to fix it.
  defp unreachable(assigns) do
    ~H"""
    <Flow.problem id="made-unreachable" title={"Other devices can't reach #{@name} yet"}>
      <p>
        Loopyard is listening only on the computer it runs on. To let devices on your network
        in, stop it there and start it again with:
      </p>
      <.code text="loopyard server start --lan" />
      <p :if={@app}>
        Or <.text_link navigate={~p"/remote"}>turn on remote access</.text_link>, and the app
        reaches {@name} from any network with nothing else to set up.
      </p>
    </Flow.problem>
    """
  end
end
