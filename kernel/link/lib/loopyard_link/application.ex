defmodule LoopyardLink.Application do
  @moduledoc false
  # Holds the link once the boot layer has entered this layer
  # (`LoopyardLink.enter/1`), so stopping the layer stops the link. As the
  # runner's or the server's dependency it is a library and holds nothing.
  use Application

  @impl true
  def start(_type, _args),
    do: Supervisor.start_link([], strategy: :one_for_one, name: LoopyardLink.Supervisor)
end
