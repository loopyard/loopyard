defmodule Loopyard.AgentVersions do
  @moduledoc """
  Which version of each coding agent (Claude Code, Codex) agents run.

  Agents roll forward by default: each machine fetches the newest release
  of every harness piece into Loopyard's own folder once a day as agents
  start (`LoopyardRunner.Tools.roll_forward/2`). On a machine whose runner
  keeps failed versions apart (`Loopyard.Installs.per_machine?/1`), a new
  version that does not start is marked bad on that machine only and the
  agent starts once more on the version before
  (`Loopyard.Agents.Server`); the pin below is for runners from before
  that, and for a person's own Pin.
  Every version an agent showed works on (it answered, then finished a
  turn or stayed up a while) is remembered as one that works (`worked/2`). When an agent will not come up on a newer one, Loopyard
  goes back to the newest that worked and pins it there (`roll_back/2`),
  saying so; the pin holds until a version newer than the one that failed
  is on the machine, or the person lifts it (`unpin/1`) or pins another. A
  pin that does not help either is lifted again: the version was not what
  was wrong. An agent that ends because its account cannot sign in, or
  because the version could not be fetched on its machine (`cause/2`),
  changes no version.

  Kept in the owner's settings (`Loopyard.Settings`), one entry per agent:
  `%{"pin" => version | nil, "auto" => boolean, "good" => [version], "from" => version}`.
  """

  alias Loopyard.{Inference.Providers, Settings}

  @key "agent_versions"
  # What a CLI says when it cannot sign in.
  @sign_in ~r/could not sign in|not (logged|signed) in|please run \/login|invalid api key|oauth token (has expired|is invalid)|authentication[_ ](failed|required)|unauthori[sz]ed/i
  @kinds Providers.kinds()
  @keep 10

  def kinds, do: @kinds

  @doc "Which agent an account runs: `claude` or `codex`."
  def kind(account), do: Providers.kind(account)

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
      # Another agent ended on the version already gone back from, or on
      # one not yet known to be past it: it goes to the pin too.
      e.pin && e.auto && version != nil && version != e.pin ->
        {:rolled_back, e.pin}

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

  @doc """
  Why an agent ended before it showed its version works, from its exit
  status and the end of what it wrote to stderr:

    * `:account`: it could not sign in (`LoopyardRunner.Acp` ends with 77
      for that; Claude Code says it in words). Not the version's doing.
    * `:fetch`: the version could not be had on the machine (not there,
      and not fetched: no network, a full disk, no Node; the runner ends
      with 69, `LoopyardRunner.Tools.unavailable/0`). Not the version's
      doing either.
    * `:version`: anything else. The version is what is gone back from.
  """
  def cause(status, tail) do
    cond do
      status == 77 -> :account
      status == LoopyardRunner.Tools.unavailable() -> :fetch
      is_binary(tail) and tail =~ @sign_in -> :account
      true -> :version
    end
  end

  @doc """
  The version a process said it was running as it started ("Running
  codex-acp 2.16.1." at the start of its stderr), or nil.
  """
  def tried(tail) when is_binary(tail) do
    case Regex.run(~r/^Running \S+ (\d+\.\d+\.\d+[\w.-]*)\.$/m, tail) do
      [_, version] -> version
      _ -> nil
    end
  end

  def tried(_), do: nil

  defp older?(a, b), do: LoopyardRunner.Tools.compare(a, b) == :lt

  defp newest_first(versions),
    do: Enum.sort(Enum.uniq(versions), &(LoopyardRunner.Tools.compare(&1, &2) != :lt))
end
