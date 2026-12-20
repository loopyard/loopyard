defmodule LoopyardWeb.AskingLineLive do
  @moduledoc """
  What is asking to be let in, over Home and the places' pages on a phone,
  where the column is not beside the page: the same rows the column's top
  shows (`LoopyardWeb.UI.Rail.rail_asking/1`), read the same way
  (`LoopyardWeb.Asking.waiting/1`), leading to the same pages. From a
  tablet's width up the column is there and this is not drawn
  (`UI.Frame.shell`).

  A LiveView of its own inside the page's, as the column is, so no page has
  to know about devices or machines asking to show them. On Machines the
  machines asking are the page's own cards, so only devices are said here.
  """
  use LoopyardWeb, :live_view

  alias LoopyardWeb.Asking

  @impl true
  def mount(_params, session, socket) do
    me = session["me"]
    if connected?(socket), do: Asking.subscribe(me)

    {:ok,
     socket
     |> assign(me: me, machines?: session["active"] != "machines")
     |> asking(), layout: false}
  end

  # Read again whenever one asks or goes, and every few seconds while any
  # waits, since a code that runs out is told only to its own page.
  defp asking(socket) do
    waiting =
      if connected?(socket),
        do:
          Enum.filter(Asking.waiting(socket.assigns.me), &(socket.assigns.machines? or !&1[:id])),
        else: []

    if waiting != [] and connected?(socket), do: Process.send_after(self(), :asking, 5_000)
    assign(socket, asking: waiting)
  end

  @impl true
  def handle_info({:asking, _digits, _info, _pid}, socket), do: {:noreply, asking(socket)}
  def handle_info(:asking, socket), do: {:noreply, asking(socket)}

  def handle_info({:machines, event}, socket)
      when is_tuple(event) and elem(event, 0) in [:asking, :answered],
      do: {:noreply, asking(socket)}

  def handle_info({:DOWN, _ref, :process, _pid, _why}, socket), do: {:noreply, asking(socket)}
  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <div :if={@asking != []} id="asking-line" class="pb-major">
      <LoopyardWeb.UI.Rail.rail_asking
        :for={device <- @asking}
        device={device}
        prefix="line-asking-"
      />
    </div>
    """
  end
end
