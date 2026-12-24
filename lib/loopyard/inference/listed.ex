defmodule Loopyard.Inference.Listed do
  @moduledoc """
  The models each version of a harness listed, by account, as the agents'
  processes said them.

  A process lists its models once, as it starts, so an agent that is not
  running only knew what its last one said: one stopped since before a
  release offered the models from before it, though its next start runs the
  version every machine runs (Brad, 2026-12-23: "when this thing is off and
  not running, it doesn't pick up the latest models"). It offers what that
  version listed for any agent instead.

  Kept in memory only: every agent says what its own last process listed as
  the server loads it (`Loopyard.Agents.Server`).
  """
  alias Loopyard.{AgentVersions, Inference.Providers}

  @table __MODULE__

  @doc "Made once, by the application, so it outlives the agents that write to it."
  def open do
    :ets.new(@table, [:named_table, :set, :public, read_concurrency: true])
    :ok
  end

  def keep(kind, account, version, [_ | _] = models)
      when is_binary(kind) and is_binary(version) do
    :ets.insert(@table, {{kind, account, version}, models})
    :ok
  end

  def keep(_kind, _account, _version, _models), do: :ok

  @doc """
  What a process of `kind` started now would list: from the version every
  machine runs, else the newest heard from; as this account's own agents
  heard it, else another account's. Only where the list follows
  the version (`Loopyard.Inference.Catalog`'s `by_version?/0`): elsewhere
  (Codex) it is what the account may use, and another's is no answer. `[]`
  when no agent has said.
  """
  def models(kind, account) do
    whose = if by_version?(kind), do: :_, else: account
    heard = :ets.match_object(@table, {{kind, whose, :_}, :_})
    versions = heard |> Enum.map(fn {{_, _, v}, _} -> v end) |> Enum.uniq()
    fleet = AgentVersions.fleet(kind)

    version =
      if fleet in versions,
        do: fleet,
        else:
          Enum.max_by(versions, & &1, &(LoopyardRunner.Tools.compare(&1, &2) != :lt), fn ->
            nil
          end)

    heard
    |> Enum.filter(fn {{_, _, v}, _} -> v == version end)
    |> Enum.sort_by(fn {{_, a, _}, _} -> {a != account, a} end)
    |> case do
      [{_, models} | _] -> models
      [] -> []
    end
  end

  defp by_version?(kind) do
    catalog = Providers.fetch(kind)[:catalog]

    is_atom(catalog) and catalog != nil and Code.ensure_loaded?(catalog) and
      function_exported?(catalog, :by_version?, 0) and catalog.by_version?()
  end
end
