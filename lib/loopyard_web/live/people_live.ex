defmodule LoopyardWeb.PeopleLive do
  @moduledoc """
  Who can use this Loopyard and from which devices, and the ways to let
  more in.

  - **Add a device** of your own: a link (and its QR code) that works once,
    or the six-digit code a device's sign-in page is showing.
  - **Invite someone** (an owner only): a link that works once and lets one
    new person in, asking their name.
  - **Remove** a device, or a person with every device of theirs: whatever
    they have open closes at once.

  An invitation is made for an address the other person's device can
  reach, so the page offers the ones this Loopyard has on a network.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Connect, Links, Pairing, People}

  @invite_ttl 24 * 60 * 60_000

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: People.subscribe()

    {:ok,
     socket
     |> assign(page_title: "People", made: nil, asking: nil, wrong: nil, here: nil, at: nil)
     |> load()}
  end

  @impl true
  def handle_params(params, uri, socket) do
    # Arrived by scanning the code a waiting device shows: what is asking
    # is looked up at once, as if its digits had been typed.
    socket =
      case {socket.assigns.live_action, params["digits"]} do
        {:allow, digits} when is_binary(digits) ->
          check(socket, digits)

        _ ->
          socket
      end

    %URI{scheme: scheme, host: host, port: port} = URI.parse(uri)
    here = "#{scheme}://#{host}:#{port}"
    network = Enum.map(Connect.browser_addresses(), &elem(&1, 0))

    # An invitation is for someone else's device, so only addresses another
    # device can reach are offered: never this computer's own loopback.
    reachable = if Connect.loopback?(here), do: [], else: [here]
    addresses = Enum.uniq(network ++ reachable)

    at =
      cond do
        socket.assigns.at in addresses -> socket.assigns.at
        here in addresses -> here
        true -> List.first(addresses)
      end

    {:noreply, assign(socket, here: here, at: at, addresses: addresses)}
  end

  defp check(socket, digits) do
    case Pairing.waiting(digits) do
      nil ->
        assign(socket,
          asking: nil,
          wrong: "No device is showing that code. Check it and try again."
        )

      info ->
        assign(socket, asking: Map.put(info, :digits, digits), wrong: nil, made: nil)
    end
  end

  # Answered from a scanned code, the page goes back to being the People page.
  defp settled(%{assigns: %{live_action: :allow}} = socket),
    do: push_patch(socket, to: ~p"/people")

  defp settled(socket), do: socket

  defp load(socket) do
    people = for person <- People.list(), do: {person, People.devices(person.id)}
    assign(socket, people: people, owner?: People.owner?(socket.assigns.person))
  end

  @impl true
  def handle_info({:people, :changed}, socket), do: {:noreply, load(socket)}
  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def handle_event("pick", %{"at" => at}, socket) do
    if at in socket.assigns.addresses,
      do: {:noreply, assign(socket, at: at, made: nil)},
      else: {:noreply, socket}
  end

  def handle_event("invite", _params, socket) do
    if socket.assigns.owner? do
      code = Links.mint("person", %{invited_by: socket.assigns.person.id}, @invite_ttl)
      {:noreply, assign(socket, made: %{kind: :person, code: code}, asking: nil, wrong: nil)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("cancel_link", _params, socket) do
    if made = socket.assigns.made, do: Links.cancel(made.code)
    {:noreply, assign(socket, made: nil)}
  end

  # The code a device's sign-in page shows: looked up, and what is asking is
  # shown before anything is allowed.
  def handle_event("check", %{"digits" => digits}, socket), do: {:noreply, check(socket, digits)}

  def handle_event("allow", _params, socket) do
    with %{digits: digits} <- socket.assigns.asking,
         do: Pairing.allow(digits, socket.assigns.person)

    {:noreply,
     socket |> assign(asking: nil) |> put_flash(:info, "Allowed. That device is in.") |> settled()}
  end

  def handle_event("deny", _params, socket) do
    with %{digits: digits} <- socket.assigns.asking, do: Pairing.refuse(digits)

    {:noreply,
     socket
     |> assign(asking: nil)
     |> put_flash(:info, "Not allowed. That device was told.")
     |> settled()}
  end



  # The link itself, and the one to send: for an address another device
  # reaches, by way of the guide that says what its browser will warn about.
  defp direct(at, code), do: at <> "/join/" <> code

  defp link(at, code) do
    if Connect.loopback?(at) or not String.starts_with?(at, "https://"),
      do: direct(at, code),
      else: Connect.guide(direct(at, code))
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.shell active={:people} socket={@socket} me={assigns[:me]} flash={@flash} title="People" tabs>
      <.section
        :if={@live_action == :allow}
        id="scanned"
        label="A device is asking to be let in"
        gutter
      >
        <.note :if={@wrong}>
          That code is not waiting any more. It was already answered, it ran out after ten minutes, or its page was closed. Have the device open Loopyard again for a new one.
        </.note>
        <.asking :if={@asking} asking={@asking} person={@person} />
      </.section>

      <%!-- Everyone who can use this Loopyard, you first. Each opens to
      their devices. --%>
      <.section id="people-list" label="Who uses this Loopyard">
        <.rows>
          <.row
            :for={{person, devices} <- ordered(@people, @person)}
            id={"person-" <> person.id}
            navigate={if person.id == @person.id, do: ~p"/people/me", else: ~p"/people/#{person.id}"}
            chevron
          >
            {person.name}
            <span :if={person.id == @person.id} class={["text-meta", quiet_class()]}>· you</span>
            <:trail>
              <span class={["text-meta", quiet_class()]}>
                {if person.role == "owner", do: "owner · "}{devices_line(devices)}
              </span>
            </:trail>
          </.row>
        </.rows>
        <.note :if={length(@people) == 1} class="px-3 pt-3" small quiet>
          Nobody else uses it yet.
        </.note>
      </.section>

      <.section :if={@owner? and !@made} id="invite" label="Invite someone" gutter>
        <.note small>
          A link that lets one new person in. It asks their name, and works once, for a day.
        </.note>
        <div><.button phx-click="invite">Make an invitation link</.button></div>
      </.section>

      <.section :if={@made} id="made" label="Invite someone" gutter>
        <Flow.problem
          :if={@addresses == []}
          id="invite-unreachable"
          title={"Other people can't reach #{Flow.name()} yet"}
        >
          <p>
            Loopyard is listening only on the computer it runs on. To let people on your network
            in, stop it there and start it again with:
          </p>
          <.code text="loopyard server start --lan" />
        </Flow.problem>
        <.note :if={@addresses != []}>
          Send this link to the person. It asks their name and lets them in. It works once, for a
          day.
        </.note>
        <.segmented
          :if={length(@addresses) > 1}
          label="The network they will be on"
          event="pick"
          name="at"
          value={@at}
          options={
            for address <- @addresses,
                host = URI.parse(address).host,
                do: {address, Connect.kind(host) <> " · " <> host}
          }
        />
        <.code :if={@at} id="made-link" text={link(@at, @made.code)} />
        <.actions>
          <button
            :if={@at}
            id="made-copy"
            type="button"
            phx-hook="Copy"
            data-text={link(@at, @made.code)}
            class={button_class(:primary)}
          >
            Copy the link
          </button>
          <.button phx-click="cancel_link">Cancel this link</.button>
        </.actions>
        <.note :if={@at} small quiet>
          They have to be on the same network as {Flow.name()}. Whoever opens the link first is let
          in, so send it only to who it is for.
        </.note>
      </.section>
    </.shell>
    """
  end

  # You first, then everyone else by name.
  defp ordered(people, me) do
    {mine, others} = Enum.split_with(people, fn {person, _} -> person.id == me.id end)
    mine ++ Enum.sort_by(others, fn {person, _} -> String.downcase(person.name) end)
  end

  defp devices_line([]), do: "not signed in"
  defp devices_line([_]), do: "1 device"
  defp devices_line(devices), do: "#{length(devices)} devices"

  attr :asking, :map, required: true
  attr :person, :map, required: true

  # The device that is asking, shown before anything is allowed: the code
  # is there to be matched against the one on that device's screen.
  defp asking(assigns) do
    ~H"""
    <div id="asking" class={["space-y-3 rounded-lg p-3", inset_class()]}>
      <p class="text-body font-semibold">Let this device in as {@person.name}?</p>
      <.facts facts={[
        {"Its screen shows", spaced(@asking.digits)},
        {"Device", @asking.name},
        {"Connecting from", @asking.ip || "unknown"}
      ]} />
      <.note small>
        Check the code against the one on that device's screen. Only allow a device you are holding, or one whose owner you are talking to. It will be able to do everything you can.
      </.note>
      <div class="flex gap-8">
        <.button id="allow" kind={:primary} phx-click="allow">Allow</.button>
        <.button id="deny" phx-click="deny">Not mine</.button>
      </div>
    </div>
    """
  end

  defp spaced(digits) do
    digits = String.replace(digits, ~r/\D/, "")
    String.slice(digits, 0, 3) <> " " <> String.slice(digits, 3, 3)
  end
end
