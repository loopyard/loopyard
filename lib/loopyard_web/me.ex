defmodule LoopyardWeb.Me do
  @moduledoc "Gives every page the name this browser goes by (see `HelloController`)."
  import Phoenix.Component, only: [assign: 2]
  import Phoenix.LiveView

  alias LoopyardWeb.Presence

  def on_mount(:default, _params, session, socket) do
    case session["name"] do
      name when is_binary(name) ->
        {:cont,
         socket
         |> assign(me: name, panes: panes?(socket))
         |> follow(name)
         |> LoopyardWeb.Fresh.watch()}

      _ ->
        {:halt, redirect(socket, to: "/hello")}
    end
  end

  # The native app draws a page's columns as panes of its own (Hyperkit's
  # split, `data-shell-pane`), and says so as it connects (app.js): the
  # page's own copies are then never seen, so they are not rendered. The
  # first, unconnected render has them; CSS hides them there.
  defp panes?(socket), do: connected?(socket) and get_connect_params(socket)["panes"] == true

  @doc "Tell the pages open under a name that it has been changed."
  def renamed(was), do: Phoenix.PubSub.broadcast(Loopyard.PubSub, topic(was), :renamed)

  defp topic(name), do: "me:" <> Presence.key(name)

  # A page holds the name it was given when it loaded. When the person
  # changes it, the page loads again where it is and is given the new one.
  defp follow(socket, name) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Loopyard.PubSub, topic(name))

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
