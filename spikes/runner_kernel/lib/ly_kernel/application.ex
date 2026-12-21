defmodule LyKernel.Application do
  @moduledoc false
  use Application

  @impl true
  def start(_type, _args) do
    # Idle unless told to be a kernel (so `mix run` of the dev tools is not one).
    children = if System.get_env("LYK_HOME"), do: [LyKernel.Link], else: []
    Supervisor.start_link(children, strategy: :one_for_one, name: LyKernel.Supervisor)
  end
end
