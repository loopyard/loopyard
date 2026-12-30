defmodule LoopyardWeb.OwnerOnly do
  @moduledoc """
  Signing an account in again is an owner's: every agent on it runs with
  what is signed in there, whoever it belongs to. A member adds accounts and
  uses the ones here. `on_mount LoopyardWeb.OwnerOnly` in a page that adds
  an account, or signs in the one its address names.
  """
  import Phoenix.LiveView

  def on_mount(:default, %{"id" => _}, _session, socket) do
    if Loopyard.People.owner?(socket.assigns[:person]),
      do: {:cont, socket},
      else:
        {:halt,
         socket
         |> put_flash(:info, "Only an owner signs an account in again.")
         |> redirect(to: "/inference")}
  end

  def on_mount(:default, _params, _session, socket), do: {:cont, socket}
end
