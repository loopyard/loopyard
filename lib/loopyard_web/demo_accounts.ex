defmodule LoopyardWeb.DemoAccounts do
  @moduledoc """
  On a demo (`Loopyard.Demo`) nobody signs in with a real account: its
  machine has none of the providers' programs, so every sign-in page would
  end in an error. They all lead to the page that says so instead.
  """
  use LoopyardWeb, :verified_routes

  @sign_ins [
    LoopyardWeb.ClaudeAccountLive,
    LoopyardWeb.CodexAccountLive,
    LoopyardWeb.GoogleAccountLive,
    LoopyardWeb.GeminiAccountLive
  ]

  def on_mount(:default, _params, _session, %{view: view} = socket) when view in @sign_ins do
    if Loopyard.Demo.open?(),
      do: {:halt, Phoenix.LiveView.redirect(socket, to: ~p"/accounts/new")},
      else: {:cont, socket}
  end

  def on_mount(:default, _params, _session, socket), do: {:cont, socket}
end
