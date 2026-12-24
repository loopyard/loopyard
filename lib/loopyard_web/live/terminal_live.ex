defmodule LoopyardWeb.TerminalLive do
  @moduledoc """
  A machine's Terminal: a login shell on it, in the page (`/machines/:id/terminal`),
  an owner's only. A page of its own: in the app a window on a Mac and a
  sheet on a phone, opened from the machine's page.

  The page only draws the terminal and says why there is none; the
  shell's bytes never pass through LiveView. The `Terminal` hook (app.js)
  fetches xterm.js (terminal.js) and opens a socket of its own
  (`LoopyardWeb.TerminalSocket`), where the server asks the gate again
  (`Loopyard.Terminals`). An app surface, so a hook is right here.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Machines, People, Terminals}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    if connected?(socket), do: Machines.subscribe()
    machine = Machines.get(id)

    {:ok,
     assign(socket,
       id: id,
       machine: machine,
       app: LoopyardWeb.Shell.app?(socket),
       page_title: if(machine, do: "Terminal on #{machine.name}", else: "Terminal"),
       owner?: People.owner?(socket.assigns.person),
       refusal: refusal(id, machine, socket.assigns.person)
     )}
  end

  # Why this page has no terminal, or nil when it can have one. Asked
  # again where the shell opens; here it only spares a page with nothing
  # to show.
  defp refusal(_id, nil, _person), do: Terminals.words(:unknown_machine)

  defp refusal(id, machine, person) do
    cond do
      not People.owner?(person) -> Terminals.words(:not_owner)
      machine.terminal == false -> Terminals.words(:off, machine.name)
      true -> Terminals.service(id) |> service_refusal(machine.name)
    end
  end

  # Not linked just now is not a page without a terminal: the terminal's
  # own socket says so and offers Reconnect, and a page that comes back
  # after this server restarted, a moment before the machine has linked
  # again, keeps the terminal it has, to take its shell up again.
  defp service_refusal(nil, _name), do: nil
  defp service_refusal("refused", name), do: Terminals.words(:refused_here, name)
  defp service_refusal("unsupported", name), do: Terminals.words(:unsupported, name)
  defp service_refusal(_available, _name), do: nil

  # The page follows the machine: a terminal that is open stays open (its
  # own socket says when it ends), but one not yet open learns that it
  # cannot be.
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
      title="Terminal"
      named={@page_title}
      facts={@machine && @machine.name}
      follow={false}
      flash={@flash}
      fill
    >
      <div :if={@refusal} id="terminal-refused" class="mx-auto w-full max-w-2xl px-mid pt-major">
        <.note>{@refusal}</.note>
      </div>
      <div
        :if={!@refusal}
        id="terminal"
        phx-hook="Terminal"
        phx-update="ignore"
        data-machine={@id}
        data-src={~p"/assets/terminal.js"}
        class="flex min-h-0 flex-1 flex-col bg-brand-ink text-neutral-200"
      >
        <div data-screen class="min-h-0 flex-1 overflow-hidden px-near pt-near"></div>
        <div
          data-status
          role="status"
          class="flex flex-none flex-wrap items-center gap-mid border-t border-white/10 px-mid py-near"
        >
          <p data-said class="min-w-0 flex-1 text-body">Opening a shell…</p>
          <button data-again type="button" style="display: none" class={button_class(:primary)}>
            Reconnect
          </button>
        </div>
        <div
          data-keys
          class="flex flex-none gap-minor border-t border-white/10 px-near py-minor md:hidden"
        >
          <button
            :for={{key, label} <- keys()}
            type="button"
            data-key={key}
            aria-pressed={if key == "ctrl", do: "false"}
            class="min-h-11 min-w-11 flex-1 rounded-lg text-body aria-pressed:bg-white/20"
          >
            {label}
          </button>
        </div>
      </div>
    </.window>
    """
  end

  defp keys,
    do: [
      {"esc", "esc"},
      {"tab", "tab"},
      {"ctrl", "ctrl"},
      {"left", "←"},
      {"up", "↑"},
      {"down", "↓"},
      {"right", "→"}
    ]
end
