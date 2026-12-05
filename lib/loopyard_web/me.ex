defmodule LoopyardWeb.Me do
  @moduledoc "Gives every page the name this browser goes by (see `HelloController`)."
  import Phoenix.Component, only: [assign: 2]

  def on_mount(:default, _params, session, socket) do
    case session["name"] do
      name when is_binary(name) ->
        {:cont, socket |> assign(me: name) |> LoopyardWeb.Fresh.watch()}

      _ ->
        {:halt, Phoenix.LiveView.redirect(socket, to: "/hello")}
    end
  end
end
