defmodule LoopyardWeb.Me do
  @moduledoc "Gives every page the person and device it was opened by (`Loopyard.People`)."
  import Phoenix.Component, only: [assign: 2]
  import Phoenix.LiveView

  def on_mount(:default, _params, session, socket) do
    # Asked again as each page opens: a device removed since the session was
    # written gets no page.
    case Loopyard.People.authenticate(session["device"]) do
      {person, device} ->
        # Whom the page's port links are for (`Loopyard.Ports.reach/2`).
        Loopyard.Ports.reader(LoopyardWeb.Shell.app?(socket))

        {:cont,
         socket
         |> assign(person: person, device: device, panes: panes?(socket))
         |> follow(person.id)
         |> leave_with(device)
         |> LoopyardWeb.Fresh.watch()}

      nil ->
        {:halt, redirect(socket, to: signed_out(session))}
    end
  end

  # A device that is removed is told so on the name its connections go by
  # (`Loopyard.People.remove_device/1`). The connection is closed for it; a
  # page that hears first goes to the sign-in page instead of going dead.
  defp leave_with(socket, device) do
    if connected?(socket),
      do: Phoenix.PubSub.subscribe(Loopyard.PubSub, Loopyard.People.socket_id(device.id))

    attach_hook(socket, :device_removed, :handle_info, fn
      %Phoenix.Socket.Broadcast{event: "disconnect"}, socket ->
        {:halt, redirect(socket, to: "/welcome?signed_out=1")}

      _other, socket ->
        {:cont, socket}
    end)
  end

  # Where a page that may not open goes: with a word about having been
  # signed out when this browser was signed in before.
  defp signed_out(%{"device" => secret}) when is_binary(secret), do: "/welcome?signed_out=1"
  defp signed_out(_session), do: "/welcome"

  # The native app draws a page's columns as panes of its own (Hyperkit's
  # split, `data-shell-pane`), and says so as it connects (app.js): the
  # page's own copies are then never seen, so they are not rendered. The
  # first, unconnected render has them; CSS hides them there.
  defp panes?(socket), do: connected?(socket) and get_connect_params(socket)["panes"] == true

  @doc "Tell the pages open for the person `id` that their name has changed."
  def renamed(id), do: Phoenix.PubSub.broadcast(Loopyard.PubSub, topic(id), :renamed)

  # By the person's id: a name is only a name, and another may take it.
  defp topic(id), do: "me:" <> id

  # A page holds the name the person had when it loaded. When they change
  # it, the page loads again where it is and is given the new one.
  defp follow(socket, id) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Loopyard.PubSub, topic(id))

    socket
    |> attach_hook(:me_at, :handle_params, fn _params, uri, socket ->
      %URI{path: path, query: query} = URI.parse(uri)
      {:cont, assign(socket, me_at: if(query, do: "#{path}?#{query}", else: path || "/"))}
    end)
    |> attach_hook(:me_renamed, :handle_info, fn
      :renamed, socket -> {:halt, redirect(socket, to: socket.assigns[:me_at] || "/")}
      _other, socket -> {:cont, socket}
    end)
  end
end
