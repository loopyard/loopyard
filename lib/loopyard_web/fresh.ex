defmodule LoopyardWeb.Fresh do
  @moduledoc """
  Keeps an open page on the stylesheet and script of the Loopyard that is
  serving it. A page left open across an upgrade reconnects to the new
  server and is sent its markup, but still holds the old stylesheet, which
  knows nothing of the new markup's classes: it draws wrong until reloaded.
  The page says which files it loaded (`phx-track-static`); when they are
  not this build's, it is loaded again, once, where it was.
  """
  import Phoenix.LiveView

  @doc "As `on_mount`, for a live session whose pages need nothing else."
  def on_mount(:default, _params, _session, socket), do: {:cont, watch(socket)}

  @doc "Reload the page when it connects holding another build's files."
  def watch(socket) do
    # Asked while mounting, the only time it can be; the address is only
    # known a step later, and a later change of address in the same page
    # (a patch) has nothing to ask.
    stale? = connected?(socket) and static_changed?(socket)

    attach_hook(socket, :fresh, :handle_params, fn _params, uri, socket ->
      if stale? do
        %URI{path: path, query: query} = URI.parse(uri)
        {:halt, redirect(socket, to: if(query, do: "#{path}?#{query}", else: path || "/"))}
      else
        {:cont, detach_hook(socket, :fresh, :handle_params)}
      end
    end)
  end
end
