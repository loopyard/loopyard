defmodule LoopyardRunner.Application do
  @moduledoc false
  use Application

  @impl true
  def start(_type, _args) do
    children =
      [
        {Registry, keys: :unique, name: LoopyardRunner.Registry},
        {DynamicSupervisor, name: LoopyardRunner.ProcSupervisor, strategy: :one_for_one}
      ] ++ link_children(LoopyardRunner.link())

    # one_for_one: the link to the mothership can drop and come back without
    # touching a single running process.
    Supervisor.start_link(children, strategy: :one_for_one, name: LoopyardRunner.Supervisor)
  end

  defp link_children(nil), do: []

  defp link_children(opts),
    do: [LoopyardRunner.Single, {LoopyardRunner.Link, opts}, LoopyardRunner.Vitals]
end
