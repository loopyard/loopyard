defmodule LoopyardWeb.ScreenLive do
  @moduledoc """
  A machine's Screen: its screen in the page (`/machines/:id/screen`),
  pointer and keyboard, an owner's only. A page of its own, as Terminal's:
  in the app a window on a Mac and a sheet on a phone, opened from the
  machine's page.

  The page only draws the screen and says why there is none; the screen's
  bytes never pass through LiveView. The `Screen` hook (app.js) fetches
  noVNC (screen.js) and opens a socket of its own
  (`LoopyardWeb.ScreenSocket`), where the server asks the gate again
  (`Loopyard.Screens`). The machine's own login (on a Mac, a user name and
  password of that Mac) is asked for in a form with no LiveView binding
  and no field names, handed to noVNC and sent only inside the screen
  sharing protocol: never to this process, never stored.

  Opened as `/machines/:id/screen?in=viewer` (a `vnc://` link in a reply,
  `Loopyard.Markdown`), the page first does what the machine's own page
  does: the screen opens in Screen Sharing on the machine the person is
  at (`LoopyardWeb.Sharing`), or they pick which, and the page says how it
  goes. A phone, or a computer that is no machine here, gets the page's
  viewer at once.

  Nothing here is a Mac's: the machine carries a screen sharing protocol's
  bytes (RFB) from whatever its system's way is, and this page shows what
  the machine reports.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Machines, People, Screens}
  alias LoopyardWeb.Sharing

  @impl true
  def mount(%{"id" => id} = params, _session, socket) do
    if connected?(socket), do: Machines.subscribe()
    machine = Machines.get(id)

    {:ok,
     socket
     |> assign(
       id: id,
       machine: machine,
       app: LoopyardWeb.Shell.app?(socket),
       page_title: if(machine, do: "Screen of #{machine.name}", else: "Screen"),
       refusal: refusal(id, machine, socket.assigns.person),
       offer: :page,
       sharing: nil
     )
     |> viewer(params)}
  end

  # Asked for in Screen Sharing: where that opens, and opened at once when
  # that is one machine. Only the first time this page connects: one that
  # comes back after a dropped link must not open Screen Sharing again.
  defp viewer(%{assigns: %{refusal: nil, id: id}} = socket, %{"in" => "viewer"}) do
    if connected?(socket) do
      offer = socket |> Sharing.seen() |> Sharing.opens(Machines.list()) |> elsewhere(id)
      socket = assign(socket, offer: offer)

      case offer do
        {:at, at, _} when at != id -> if first?(socket), do: share(socket, at), else: socket
        _ -> socket
      end
    else
      assign(socket, offer: :looking)
    end
  end

  defp viewer(socket, _params), do: socket

  defp first?(socket), do: (get_connect_params(socket) || %{})["_mounts"] in [0, nil]

  # A machine does not show its own screen to itself.
  defp elsewhere({:choose, list}, id) do
    case List.keydelete(list, id, 0) do
      [] -> :page
      list -> {:choose, list}
    end
  end

  defp elsewhere(offer, _id), do: offer

  defp share(socket, at) do
    %{id: id, offer: offer, person: person, device: device} = socket.assigns

    case Sharing.start(id, offer, at, person, device) do
      :no -> socket
      sharing -> assign(socket, sharing: sharing)
    end
  end

  @impl true
  def handle_event("share", %{"at" => at}, socket) when is_binary(at),
    do: {:noreply, share(socket, at)}

  def handle_event("in_page", _params, socket),
    do: {:noreply, assign(socket, offer: :page, sharing: nil)}

  # Why this page has no screen, or nil when it can have one. Asked again
  # where the screen opens; here it only spares a page with nothing to show.
  defp refusal(_id, nil, _person), do: Screens.words(:unknown_machine)

  defp refusal(id, machine, person) do
    cond do
      not People.owner?(person) -> Screens.words(:not_owner)
      machine.screen == false -> Screens.words(:off, machine.name)
      true -> Screens.service(id) |> service_refusal(machine.name)
    end
  end

  defp service_refusal(nil, name), do: Screens.words(:offline, name)
  defp service_refusal("refused", name), do: Screens.words(:refused_here, name)
  defp service_refusal("unsupported", name), do: Screens.words(:unsupported, name)
  # "available" or "off": the machine looks again as it opens (turned on
  # at that Mac a moment ago), and the socket says if it still is off.
  defp service_refusal(_available_or_off, _name), do: nil

  # A screen that is open stays open (its own socket says when it ends),
  # but one not yet open learns that it cannot be, or now can.
  @impl true
  def handle_info({:machines, _}, socket) do
    machine = Machines.get(socket.assigns.id)

    {:noreply,
     assign(socket,
       machine: machine,
       refusal:
         socket.assigns.refusal && refusal(socket.assigns.id, machine, socket.assigns.person)
     )}
  end

  def handle_info({:screen_forward, id, said}, %{assigns: %{sharing: %{id: id}}} = socket),
    do: {:noreply, update(socket, :sharing, &%{&1 | said: said})}

  def handle_info(_other, socket), do: {:noreply, socket}

  defp at?({:at, at, _}, id), do: at == id
  defp at?(_offer, _id), do: false

  # Under way or open: nothing to press but the page's own viewer.
  defp going?(%{said: said}), do: said in [:waiting, :open]
  defp going?(nil), do: false

  # What the page says while the screen is Screen Sharing's.
  defp said(%{sharing: %{} = sharing, machine: machine}),
    do: Sharing.words(sharing, machine, Machines.list())

  defp said(%{offer: {:at, id, _}, machine: %{id: id, name: name}}),
    do: "You are at #{name}, so its screen is the one in front of you."

  defp said(%{offer: {:choose, _}, machine: machine}),
    do: "Open #{machine.name}'s screen in Screen Sharing on"

  defp said(%{offer: {:at, _, here}, machine: machine}),
    do: "#{machine.name}'s screen opens in Screen Sharing on #{here}."

  defp said(%{machine: machine}), do: "Opening #{machine.name}'s screen."

  @impl true
  def render(assigns) do
    ~H"""
    <.window
      app={@app}
      back={~p"/machines/#{@id}"}
      back_label={(@machine && @machine.name) || "Machines"}
      title="Screen"
      named={@page_title}
      facts={@machine && @machine.name}
      follow={false}
      flash={@flash}
      fill
    >
      <div :if={@refusal} id="screen-refused" class="mx-auto w-full max-w-2xl px-mid pt-major">
        <.note>{@refusal}</.note>
      </div>
      <div
        :if={!@refusal && @offer != :page}
        id="screen-sharing"
        class="mx-auto w-full max-w-2xl space-y-mid px-mid pt-major"
      >
        <p id="screen-sharing-said" role="status" class="text-lead">
          {said(%{sharing: @sharing, offer: @offer, machine: @machine})}
        </p>
        <ul :if={match?({:choose, _}, @offer) && !going?(@sharing)} id="screen-open-on">
          <.row
            :for={{at, name} <- elem(@offer, 1)}
            id={"screen-on-#{at}"}
            phx-click="share"
            phx-value-at={at}
          >
            {name}
          </.row>
        </ul>
        <div :if={@offer != :looking} class="flex flex-wrap gap-near">
          <.button
            :if={match?({:at, _, _}, @offer) && !at?(@offer, @id) && !going?(@sharing)}
            id="screen-share-again"
            kind={:primary}
            phx-click="share"
            phx-value-at={elem(@offer, 1)}
          >
            Open Screen Sharing
          </.button>
          <.button :if={!at?(@offer, @id)} id="screen-in-page" phx-click="in_page">
            Show it in this page
          </.button>
        </div>
      </div>
      <div
        :if={!@refusal && @offer == :page}
        id="screen"
        phx-hook="Screen"
        phx-update="ignore"
        data-machine={@id}
        data-name={@machine.name}
        data-src={~p"/assets/screen.js"}
        class="flex min-h-0 flex-1 flex-col bg-brand-ink text-neutral-200"
      >
        <form
          id="screen-login"
          data-login
          style="display: none"
          class="mx-auto w-full max-w-md space-y-near px-mid py-mid"
        >
          <p data-login-note class="text-body">
            {@machine.name} asks for its own user name and password, the ones used at it.
            They go only to {@machine.name}, inside the screen sharing connection; Loopyard
            does not see or keep them.
          </p>
          <label class="block space-y-minor">
            <span class="text-meta">User name</span>
            <input
              data-user
              type="text"
              autocomplete="username"
              autocapitalize="off"
              spellcheck="false"
              class={input_class()}
            />
          </label>
          <label class="block space-y-minor">
            <span class="text-meta">Password</span>
            <input
              data-password
              type="password"
              autocomplete="current-password"
              class={input_class()}
            />
          </label>
          <button type="submit" class={button_class(:primary)}>Sign in to {@machine.name}</button>
        </form>
        <div data-screen class="min-h-0 flex-1 overflow-hidden"></div>
        <div
          data-status
          role="status"
          class="flex flex-none flex-wrap items-center gap-mid border-t border-white/10 px-mid py-near"
        >
          <p data-said class="min-w-0 flex-1 text-body">Opening {@machine.name}'s screen…</p>
          <button data-again type="button" style="display: none" class={button_class(:primary)}>
            Reconnect
          </button>
        </div>
        <div class="flex flex-none gap-minor border-t border-white/10 px-near py-minor md:hidden">
          <button data-keyboard type="button" class="min-h-11 flex-1 rounded-lg text-body">
            Keyboard
          </button>
          <textarea
            data-typing
            aria-label="Type on the machine"
            autocapitalize="off"
            autocomplete="off"
            spellcheck="false"
            class="sr-only"
          ></textarea>
        </div>
      </div>
    </.window>
    """
  end
end
