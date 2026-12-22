defmodule LoopyardRunner.Application do
  @moduledoc false
  use Application

  @impl true
  def start(_type, _args) do
    # Idle until `LoopyardRunner.attach/1` adds the link to a mothership.
    children = [
      {Registry, keys: :unique, name: LoopyardRunner.Registry},
      # What this end sees of its links (`LoopyardRunner.WireMeter`).
      LoopyardRunner.WireMeter,
      LoopyardRunner.TreeWatch,
      {DynamicSupervisor, name: LoopyardRunner.ProcSupervisor, strategy: :one_for_one},
      # Shells a keeper holds while no stream carries them (`LoopyardRunner.Shell`).
      {Task.Supervisor, name: LoopyardRunner.Kept}
    ]

    # one_for_one: the link to the mothership can drop and come back without
    # touching a single running process.
    Supervisor.start_link(children, strategy: :one_for_one, name: LoopyardRunner.Supervisor)
  end
end
