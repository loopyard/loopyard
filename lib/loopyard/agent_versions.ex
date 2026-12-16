defmodule Loopyard.AgentVersions do
  @moduledoc """
  Which version of each coding agent (Claude Code, Codex) agents run.

  Agents roll forward by default: Claude Code updates itself, and the
  newest codex-acp is installed as agents start (`LoopyardRunner.Tools`).
  Every version an agent came up on is remembered as one that works
  (`worked/2`). When an agent will not come up on a newer one, Loopyard
  goes back to the newest that worked and pins it there (`roll_back/2`),
  saying so; the pin holds until the person lifts it (`unpin/1`) or pins
  another. A pin that does not help either is lifted again: the version
  was not what was wrong.

  Kept in the owner's settings (`Loopyard.Settings`), one entry per agent:
  `%{"pin" => version | nil, "auto" => boolean, "good" => [version], "from" => version}`.
  """

  alias Loopyard.{Accounts, Settings}

  @key "agent_versions"
  @kinds ["claude", "codex"]
  @keep 10

  def kinds, do: @kinds

  @doc "Which agent an account runs: `claude` or `codex`."
  def kind(account), do: if(Accounts.codex?(account), do: "codex", else: "claude")

  defp all, do: Settings.get(@key) || %{}
  defp get(kind), do: Map.get(all(), kind, %{})

  defp put(kind, entry) do
    Settings.put(@key, Map.put(all(), kind, entry))
    Loopyard.broadcast("agent_versions", {:agent_versions, :changed})
    :ok
  end

  def subscribe, do: Loopyard.subscribe("agent_versions")

  @doc "The version agents of `kind` are held at, or nil: the newest."
  def pin(kind) when kind in @kinds, do: get(kind)["pin"]

  @doc "Everything known about `kind`: `%{pin:, auto:, from:, good:}`."
  def info(kind) when kind in @kinds do
    e = get(kind)
    %{pin: e["pin"], auto: e["auto"] == true, from: e["from"], good: e["good"] || []}
  end

  @doc "Hold agents of `kind` at `version`."
  def pin(kind, version) when kind in @kinds and is_binary(version),
    do: put(kind, Map.merge(get(kind), %{"pin" => version, "auto" => false, "from" => nil}))

  @doc "Let agents of `kind` roll forward again."
  def unpin(kind) when kind in @kinds,
    do: put(kind, Map.merge(get(kind), %{"pin" => nil, "auto" => false, "from" => nil}))

  @doc "An agent of `kind` came up on `version`: one that works."
  def worked(kind, version) when kind in @kinds and is_binary(version) do
    good = get(kind)["good"] || []

    if version in good,
      do: :ok,
      else:
        put(kind, Map.put(get(kind), "good", Enum.take(newest_first([version | good]), @keep)))
  end

  def worked(_kind, _version), do: :ok

  @doc """
  An agent of `kind` did not come up on `version` (nil when not known). If
  an older version has worked, agents go back to it and are pinned there:
  `{:rolled_back, to}`. If they were pinned there by an earlier roll back,
  that did not help, and the pin is lifted: `:unpinned`. Otherwise
  `:none`.
  """
  def roll_back(kind, version) when kind in @kinds do
    e = info(kind)

    cond do
      e.pin && e.auto ->
        unpin(kind)
        :unpinned

      e.pin ->
        :none

      to = Enum.find(e.good, &(version == nil or older?(&1, version))) ->
        if to == version do
          :none
        else
          put(kind, Map.merge(get(kind), %{"pin" => to, "auto" => true, "from" => version}))
          {:rolled_back, to}
        end

      true ->
        :none
    end
  end

  defp older?(a, b), do: LoopyardRunner.Tools.compare(a, b) == :lt

  defp newest_first(versions),
    do: Enum.sort(Enum.uniq(versions), &(LoopyardRunner.Tools.compare(&1, &2) != :lt))
end
