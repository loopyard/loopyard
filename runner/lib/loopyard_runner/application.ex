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

  # Its code may be about to be replaced in this VM: the log must not go on
  # asking it (`LoopyardRunner.CLI.quiet_dials/0`).
  @impl true
  def stop(_state), do: :logger.remove_primary_filter(:loopyard_runner_dials)
end
