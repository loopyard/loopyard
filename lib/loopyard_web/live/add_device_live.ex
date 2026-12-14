defmodule LoopyardWeb.AddDeviceLive do
  @moduledoc """
  Adding a device: the one page for it, whatever the device is and
  wherever it is. Three ways, the same three moves each: get the other
  device to this Loopyard, have it show a code, allow it here.

  - **The Loopyard app.** A connect link (`Loopyard.Connect`) as a code to
    scan or a link to send. It carries this Loopyard's address and key, so
    the app knows what it is talking to: through the relay when remote
    access is on, and on this network otherwise. An app that arrives by
    this page's link asks on `LoopyardWeb.Asking.topic/1` (this person's
    pages only); one that arrives by its kept address, with no link, on
    `LoopyardWeb.Asking.topic/0`.
  - **A web browser**, on the same network. A link that only asks
    (`Loopyard.Links`, kind "ask"), by way of the page that explains the
    browser's certificate warning before it comes. Each step is ticked off
    when it really happens (`LoopyardWeb.JoinController.topic/1`), and it
    asks on `LoopyardWeb.Asking.topic/1` like the app.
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
        Loopyard.subscribe(Asking.topic(socket.assigns.person.id))
        Loopyard.Remote.subscribe()

        Enum.reduce(Pairing.from_app(socket.assigns.person.id), socket, fn {digits, info, pid},
                                                                           socket ->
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

  # Where another device finds this Loopyard (`Connect.reach/2`).
  defp reach(socket) do
    found = Connect.reach(socket.assigns.here, socket.assigns.relayed?)
    assign(socket, at: found.browser, app_at: found.app, remote?: Loopyard.Remote.origin() != nil)
  end

  # A new asking link, good for ten minutes, and said to have run out then.
  defp fresh(socket) do
    # The code before it stops working: only the one on the page asks.
    if socket.assigns.code, do: Links.cancel(socket.assigns.code)
    code = Links.mint("ask", %{person_id: socket.assigns.person.id}, @ttl)
    Loopyard.subscribe(JoinController.topic(code))
    Process.send_after(self(), {:ran_out, code}, @ttl)
    assign(socket, code: code, expired: false, opened: nil, guided: nil)
  end

  defp listed(socket, digits, info, pid) do
    if pid, do: Process.monitor(pid)
    assign(socket, asking: Asking.add(socket.assigns.asking, Asking.entry(info, digits, pid)))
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

  def handle_info({:asking_ready, digits, mark}, socket),
    do: {:noreply, assign(socket, asking: Asking.ready(socket.assigns.asking, digits, mark))}

  # A card went: the ones below it moved up, and wait again.
  def handle_info({:DOWN, _ref, :process, pid, _reason}, socket),
    do: {:noreply, assign(socket, asking: Asking.gone(socket.assigns.asking, pid))}

  # Ten minutes on, the link no longer works. Said, with the way on, unless
  # a device is already through it.
  def handle_info({:ran_out, code}, %{assigns: %{code: code, used: nil}} = socket),
    do: {:noreply, assign(socket, expired: true)}

  # Remote access went on or off: the app's address is another now.
  def handle_info(:remote, socket), do: {:noreply, reach(socket)}

  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def handle_event("with", %{"with" => with}, socket) when with in ~w(app browser code),
    do: {:noreply, push_patch(socket, to: ~p"/devices/new?#{[with: with]}", replace: true)}

  # Another code, after the last ran out, or another device after one is in.
  def handle_event("again", _params, socket) do
    {:noreply, socket |> assign(used: nil, already: nil, wrong: nil) |> fresh()}
  end

  def handle_event("allow", params, socket) do
    case Asking.pick(socket.assigns.asking, params, :allow) do
      nil ->
        {:noreply, assign(socket, wrong: Asking.wrong())}

      %{digits: digits} = entry ->
        case Pairing.allow(digits, socket.assigns.person) do
          :ok ->
            # One device at a time: the link stops asking once one is let in,
            # and anything else waiting is turned away, to ask again if it is
            # wanted. A stranger's request never outlives the one allowed.
            Links.cancel(socket.assigns.code)

            for other <- socket.assigns.asking,
                other.digits != digits,
                do: Pairing.refuse(other.digits, :other_allowed)

            {:noreply, assign(socket, used: entry.name, asking: [], wrong: nil)}

          :error ->
            # Its page closed, or its code ran out and it is showing another.
            {:noreply,
             socket
             |> assign(asking: Enum.reject(socket.assigns.asking, &(&1.digits == digits)))
             |> put_flash(:error, "That device is no longer waiting. Have it ask again.")}
        end
    end
  end

  # A device already on its sign-in page shows a code, typed here. What is
  # asking is shown before anything is allowed.
  def handle_event("check", %{"digits" => digits}, socket) when is_binary(digits) do
    clean = String.replace(digits, ~r/\D/, "")

    case Pairing.waiting(clean) do
      nil ->
        {:noreply,
         assign(socket,
           wrong:
             "No device is showing that code. Check the six digits on its screen and try again."
         )}

      info ->
        {:noreply,
         socket |> listed(clean, Map.put(info, :typed, true), nil) |> assign(wrong: nil)}
    end
  end

  def handle_event("deny", params, socket) do
    case Asking.pick(socket.assigns.asking, params, :deny) do
      nil ->
        {:noreply, socket}

      %{digits: digits} ->
        Pairing.refuse(digits)

        {:noreply,
         assign(socket,
           asking: Enum.reject(socket.assigns.asking, &(&1.digits == digits)),
           wrong: nil
         )}
    end
  end

  # Anything else a page can send: nothing happens.
  def handle_event(_event, _params, socket), do: {:noreply, socket}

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
      assigns.used -> 3
      assigns.opened || assigns.asking != [] -> 2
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
      panes={assigns[:panes] == true}
      active={:devices}
      socket={@socket}
      me={assigns[:person]}
      flash={@flash}
      title="Add a device"
      back={~p"/devices"}
      back_label="Devices"
      centered
    >
      <:sub>
        Sign in to {@name} on another phone, tablet or computer, as {@person.name}.
      </:sub>

      <div class="max-w-2xl px-mid">
        <.segmented
          label="How the other device will use Loopyard"
          event="with"
          name="with"
          value={to_string(@with)}
          options={[{"app", "Loopyard app"}, {"browser", "Web browser"}, {"code", "Enter a code"}]}
        />
        <p id="add-way" class={["pt-mid text-body", quiet_class()]}>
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

        <div class="pt-apart">
          <%!-- The app. --%>
          <div :if={@with == :app}>
            <Flow.unreachable :if={!@app_link} name={@name} app />
            <Flow.steps :if={@app_link} id="add-steps">
              <Flow.step n={1} now={@now} title="Connect the Loopyard app on another device">
                <Flow.handoff
                  id="add-app"
                  link={@app_link}
                  label={"QR code that opens #{@name} in the Loopyard app"}
                  spent={@used != nil}
                  open={!@app? && "Open in the app on this device"}
                  share={@app?}
                >
                  Scan this code with the other device, or send it the link.
                </Flow.handoff>
                <p id="add-needs-app" class="pt-mid">
                  It needs the Loopyard app:
                  <.text_link href="https://loopyard.ai/apps" target="_blank" rel="noopener">get the app</.text_link>
                </p>
                <Flow.problem
                  :if={@expired && !@used}
                  id="add-expired"
                  title="That code is ten minutes old"
                >
                  <p>It still opens {@name} in the app, but a fresh one is quicker to allow.</p>
                  <.button kind={:primary} phx-click="again">Show a new code</.button>
                </Flow.problem>
                <p id="add-key" class="pt-mid">
                  The app asks before it connects. Check the key it shows ends <span class="literal font-semibold text-neutral-900 dark:text-white">…{Loopyard.ServerKey.tail()}</span>, then choose Connect.
                </p>
                <p :if={!@remote?} id="add-local" class="pt-mid">
                  This works on the same network as {@name}. To use the app from anywhere,
                  <.text_link navigate={~p"/remote"}>turn on remote access</.text_link>
                  first.
                </p>
              </Flow.step>
              <Flow.step n={2} now={@now} title="Allow it here">
                The app shows a code, and it shows here too. Allow it once the two match.
                <p
                  :if={@opened && @asking == [] && !@used}
                  id="add-opened"
                  class="pt-mid font-semibold"
                >
                  Opened on {@opened}. Waiting for its code…
                </p>
                <Asking.cards entries={@asking} wrong={@wrong} />
              </Flow.step>
            </Flow.steps>
          </div>

          <%!-- A browser. --%>
          <div :if={@with == :browser}>
            <Flow.unreachable :if={!@at} name={@name} />
            <Flow.steps :if={@at} id="add-steps">
              <Flow.step n={1} now={@now} title="Open the link on the other device">
                <Flow.handoff
                  id="made"
                  link={@browser_link}
                  label="QR code of the sign-in link"
                  spent={@spent?}
                >
                  Scan this code with the other device, or send it the link to open in a browser.
                </Flow.handoff>
                <p :if={!@spent?} class="pt-mid">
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
                <p :if={@guided && !@opened && !@used} id="add-guided" class="pt-mid font-semibold">
                  {@guided} is on this step now.
                </p>
              </Flow.step>
              <Flow.step n={if @warns?, do: 3, else: 2} now={@now} title="Allow it here">
                The other device shows a code, and it shows here too. Allow it once the two match.
                <p
                  :if={@opened && @asking == [] && !@used}
                  id="add-opened"
                  class="pt-mid font-semibold"
                >
                  Opened on {@opened}. Waiting for its code…
                </p>
                <Asking.cards entries={@asking} wrong={@wrong} />
              </Flow.step>
            </Flow.steps>
          </div>

          <%!-- A code, for a device already showing one. --%>
          <div :if={@with == :code}>
            <form :if={!@used} id="check" phx-submit="check">
              <.field label="The six digits on the other device">
                <div class="flex items-end gap-mid">
                  <%!-- One box for the whole code, so it pastes, autofills and
                  reads as one thing. A space between the threes is fine. --%>
                  <.input
                    name="digits"
                    literal
                    inputmode="numeric"
                    autocomplete="one-time-code"
                    pattern="[0-9]{3} ?[0-9]{3}"
                    maxlength="7"
                    required
                    title="The six digits the other device shows"
                    placeholder="000 000"
                    class="tracking-[0.15em]"
                  />
                  <.button type="submit" kind={:primary}>Find it</.button>
                </div>
              </.field>
              <.alert :if={@wrong} class="mt-mid">{@wrong}</.alert>
              <p class={["pt-mid text-meta", quiet_class()]}>
                You see what is asking, and from where, before anything is allowed.
              </p>
            </form>
            <Asking.cards entries={@asking} />
          </div>

          <%!-- Where it ends: what happened, and the ways on. --%>
          <div :if={@used} id="add-done" class={["mt-apart", @with != :code && "pl-apart"]}>
            <p :if={!@already} class={["text-lead font-semibold", tone_class(:good)]}>
              {@used} is signed in as {@person.name}.
            </p>
            <p :if={@already} class="text-lead font-semibold">
              {@used} was already signed in as {@already.name}.
            </p>
            <.note :if={@already && @already.id != @person.id} class="pt-near">
              To use it as {@person.name}, sign out on it first, then add it again.
            </.note>
            <div class="flex flex-wrap gap-mid pt-major">
              <.link navigate={~p"/devices"} class={button_class(:primary)}>Done</.link>
              <.button phx-click="again">Add another device</.button>
            </div>
          </div>
        </div>
      </div>
    </.shell>
    """
  end
end
