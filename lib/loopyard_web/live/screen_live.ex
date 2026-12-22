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

  Nothing here is a Mac's: the machine carries a screen sharing protocol's
  bytes (RFB) from whatever its system's way is, and this page shows what
  the machine reports.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Machines, People, Screens}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    if connected?(socket), do: Machines.subscribe()
    machine = Machines.get(id)

    {:ok,
     assign(socket,
       id: id,
       machine: machine,
       app: LoopyardWeb.Shell.app?(socket),
       page_title: if(machine, do: "Screen of #{machine.name}", else: "Screen"),
       refusal: refusal(id, machine, socket.assigns.person)
     )}
  end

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

  def handle_info(_other, socket), do: {:noreply, socket}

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
        :if={!@refusal}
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
