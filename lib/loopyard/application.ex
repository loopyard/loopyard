defmodule Loopyard.Application do
  @moduledoc false
  use Application

  @impl true
  def start(_type, _args) do
    File.mkdir_p!(Loopyard.home())
    File.chmod(Loopyard.home(), 0o700)

    children =
      [
        {Phoenix.PubSub, name: Loopyard.PubSub},
        Loopyard.Store,
        Loopyard.Machines,
        {Registry, keys: :unique, name: Loopyard.Agents.Registry},
        {DynamicSupervisor, name: Loopyard.Agents.Supervisor, strategy: :one_for_one},
        LoopyardWeb.Endpoint
      ] ++ local_runner()

    # rest_for_one: the endpoint (and with it every runner's socket) comes up
    # only after the things a runner's first message needs.
    Supervisor.start_link(children, strategy: :rest_for_one, name: Loopyard.Supervisor)
  end

  defp local_runner do
    if Application.get_env(:loopyard, :local_runner), do: [Loopyard.LocalRunner], else: []
  end

  @impl true
  def config_change(changed, _new, removed) do
    LoopyardWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
