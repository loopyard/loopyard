defmodule Aural.Application do
  @moduledoc false
  use Application

  @impl true
  def start(_type, _args),
    do: Supervisor.start_link([Aural.Channel], strategy: :one_for_one, name: Aural.Supervisor)
end
