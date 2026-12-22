defmodule LoopyardWeb.PeopleLive do
  @moduledoc """
  Who can use this Loopyard and from which devices, and the ways to let
  more in.

  - **Invite someone** (an owner only): a link that works once and lets one
    new person in, asking their name.
  - **Remove** a device, or a person with every device of theirs: whatever
    they have open closes at once.

  An invitation is made for an address the other person's device can
  reach, so the page offers the ones this Loopyard has on a network.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Connect, Links, People}
  alias LoopyardWeb.UI.Devices

  @invite_ttl 24 * 60 * 60_000

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: People.subscribe()

    {:ok,
     socket
     |> assign(page_title: "People", made: nil, here: nil, at: nil)
     |> load()}
  end

  @impl true
  def handle_params(_params, uri, socket) do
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
      {:noreply, assign(socket, made: %{kind: :person, code: code})}
    else
      {:noreply, socket}
    end
  end

  def handle_event("cancel_link", _params, socket) do
    if made = socket.assigns.made, do: Links.cancel(made.code)
    {:noreply, assign(socket, made: nil)}
  end

  # The link itself, and the one to send: for an address another device
  # reaches, by way of the guide that says what its browser will warn about.
  defp direct(at, code), do: at <> "/join/" <> code

  defp link(at, code) do
    if Connect.loopback?(at) or not String.starts_with?(at, "https://"),
      do: direct(at, code),
      else: Connect.guide(direct(at, code))
  end

  # Invite someone: a page of its own, which the place's + opens (the
  # app's toolbar, as every place's add). Opening it makes nothing; the
  # link is made by its one button, and works once.
  @impl true
  def render(%{live_action: :new} = assigns) do
    ~H"""
    <.shell
      panes={assigns[:panes] == true}
      active={:people}
      socket={@socket}
      me={assigns[:person]}
      flash={@flash}
      title="Invite someone"
      back={~p"/people"}
      back_label="People"
      narrow
    >
      <.section :if={!@made} id="invite" gutter>
        <.note :if={@owner?}>
          Make a link and send it to the person. It asks their name and lets them in. It works
          once, for a day.
        </.note>
        <.note :if={!@owner?}>Only an owner can invite someone.</.note>
        <.actions :if={@owner?}>
          <.button id="invite-make" phx-click="invite" kind={:primary}>Make an invite link</.button>
        </.actions>
      </.section>
      <.section :if={@made} id="made" gutter>
        <Flow.problem
          :if={@addresses == []}
          id="invite-unreachable"
          title={"Other people can't reach #{Flow.name()} yet"}
        >
          <p>
            Loopyard is listening only on the computer it runs on. To let people on your network
            in, stop it there and start it again with:
          </p>
          <.code copy text="loopyard server start --lan" />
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
        <.code :if={@at} copy id="made-link" text={link(@at, @made.code)} />
        <.actions>
          <.button
            :if={@at}
            id="made-copy"
            type="button"
            phx-hook="Copy"
            data-text={link(@at, @made.code)}
            kind={:primary}
          >
            Copy the link
          </.button>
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

  def render(assigns) do
    ~H"""
    <.shell
      panes={assigns[:panes] == true}
      active={:people}
      socket={@socket}
      me={assigns[:person]}
      flash={@flash}
      title="People"
      tabs
      add={if @owner?, do: ~p"/people/new"}
      add_label="Invite someone"
    >
      <%!-- Everyone who can use this Loopyard, you first. Each opens to
      their devices. --%>
      <.listing id="people-list" lead="Person" cols={["Role", "Devices", "Last seen"]}>
        <.person_row
          :for={{person, devices} <- ordered(@people, @person)}
          person={person}
          devices={devices}
          me?={person.id == @person.id}
        />
      </.listing>
    </.shell>
    """
  end

  # You first, then everyone else by name.
  defp ordered(people, me) do
    {mine, others} = Enum.split_with(people, fn {person, _} -> person.id == me.id end)
    mine ++ Enum.sort_by(others, fn {person, _} -> String.downcase(person.name) end)
  end

  attr :person, :map, required: true
  attr :devices, :list, required: true
  attr :me?, :boolean, default: false

  # One person in the list of them: their initial and name, then their
  # role, how many devices they are signed in on, and when one of them was
  # last here.
  defp person_row(assigns) do
    seen =
      assigns.devices
      |> Enum.map(& &1.last_seen_at)
      |> Enum.reject(&is_nil/1)
      |> Enum.max(fn -> nil end)

    assigns = assign(assigns, seen: seen)

    ~H"""
    <.listing_row id={"person-" <> @person.id}>
      <:mark>
        <span
          class={[
            "inline-flex size-10 flex-none items-center justify-center rounded-full text-body font-semibold uppercase",
            inset_class(),
            quiet_class()
          ]}
          aria-hidden="true"
        >
          {String.first(@person.name)}
        </span>
      </:mark>
      <:title>
        <.listing_link navigate={if @me?, do: ~p"/people/me", else: ~p"/people/#{@person.id}"}>
          {@person.name}
        </.listing_link>
      </:title>
      <:sub>{if @me?, do: "You · "}Joined {Devices.day(@person.created_at)}</:sub>
      <:cell label="Role">{if @person.role == "owner", do: "Owner", else: "Member"}</:cell>
      <:cell label="Devices">
        <span class="tabular-nums">{devices_count(@devices)}</span>
      </:cell>
      <:cell label="Last seen">{Devices.seen(@seen)}</:cell>
    </.listing_row>
    """
  end

  defp devices_count([]), do: "Not signed in"
  defp devices_count([_]), do: "1 device"
  defp devices_count(devices), do: "#{length(devices)} devices"
end
