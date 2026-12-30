defmodule Loopyard.AgentVersions do
  @moduledoc """
  Which version of each harness piece (Claude Code, Codex, and the Node
  Loopyard fetches for Codex) every machine runs: one version for all of
  them, named here (`fleet/1`).

  The server looks for each piece's newest release once a day, and when an
  owner presses Check for updates (`Loopyard.Harnesses`), and keeps it
  (`released/2`). That release is the version for every machine, unless:

    * an owner pinned one (`pin/2`): that one, until unpinned;
    * it did not start on some machine (`hold/2`, from the conservative
      signal `Loopyard.Agents.Server` already used to go back): it is held
      back for every machine, and they all stay on, or go back to, the
      newest version that worked (`worked/2`) and is not held, until a
      newer release comes. If the version gone back to does not start
      either, the version was not the problem: the hold is taken back
      (`:released`).

  Before the server has found any release (a fresh server, no network) the
  answer is nil, and each machine runs what it has, as before. An agent
  that ends because its account cannot sign in, or because the version
  could not be fetched on its machine (`cause/2`), changes no version.

  Kept in the owner's settings (`Loopyard.Settings`), one entry per piece:
  `%{"pin", "good", "held", "latest", "checked", "error"}`. An entry from
  before (an automatic pin: `"auto" => true, "from" => v`) is read as `v`
  held.
  """

  alias Loopyard.{Inference.Providers, Settings}

  @key "agent_versions"
  # What a CLI says when it cannot sign in.
  @sign_in ~r/could not sign in|not (logged|signed) in|please run \/login|invalid api key|oauth token (has expired|is invalid)|authentication[_ ](failed|required)|unauthori[sz]ed/i
  @kinds Providers.kinds()
  # The pieces whose release is looked for: each kind, and Node.
  @pieces @kinds ++ ["node"]
  @keep 10

  def kinds, do: @kinds
  def pieces, do: @pieces

  @doc "Which agent an account runs: `claude` or `codex`."
  def kind(account), do: Providers.kind(account)

  defp all, do: Settings.get(@key) || %{}
  defp get(kind), do: all() |> Map.get(kind, %{}) |> migrate()

  # An automatic pin from before (going back from `from`) is a hold.
  defp migrate(%{"auto" => true, "from" => from} = e) when is_binary(from) do
    e
    |> Map.drop(["auto", "from"])
    |> Map.put("pin", nil)
    |> Map.update("held", [from], &Enum.uniq([from | &1]))
  end

  defp migrate(e), do: Map.drop(e, ["auto", "from"])

  defp put(kind, entry) do
    before = fleet(kind)
    Settings.put(@key, Map.put(all(), kind, entry))
    Loopyard.broadcast("agent_versions", {:agent_versions, :changed})
    if fleet(kind) != before, do: Loopyard.broadcast("agent_versions", {:fleet, kind})
    :ok
  end

  def subscribe, do: Loopyard.subscribe("agent_versions")

  @doc """
  The version every machine runs of `piece`, or nil while none is known:
  the owner's pin; else the newest release unless it is held back; else,
  when something is held, the newest version that worked and is not held.
  """
  def fleet(piece) when piece in @pieces do
    e = get(piece)
    held = e["held"] || []

    cond do
      is_binary(e["pin"]) ->
        e["pin"]

      is_binary(e["latest"]) and e["latest"] not in held ->
        e["latest"]

      # Nothing found yet, and nothing held: each machine runs its own.
      held == [] ->
        nil

      true ->
        Enum.find(e["good"] || [], &(&1 not in held))
    end
  end

  @doc "The version agents of `kind` are pinned at by an owner, or nil."
  def pin(kind) when kind in @kinds, do: get(kind)["pin"]

  @doc """
  Everything known about `piece`: `%{fleet:, pin:, good:, held:, latest:,
  checked:, error:}`.
  """
  def info(piece) when piece in @pieces do
    e = get(piece)

    %{
      fleet: fleet(piece),
      pin: e["pin"],
      good: e["good"] || [],
      held: newest_first(e["held"] || []),
      latest: e["latest"],
      checked: e["checked"],
      error: e["error"]
    }
  end

  @doc "Hold every machine's agents of `kind` at `version`."
  def pin(kind, version) when kind in @kinds and is_binary(version) do
    # It becomes part of a command on every machine.
    if version =~ ~r/\A[0-9][0-9A-Za-z.+-]{0,63}\z/,
      do: put(kind, Map.put(get(kind), "pin", version)),
      else: :error
  end

  @doc "Let agents of `kind` follow the newest release again."
  def unpin(kind) when kind in @kinds, do: put(kind, Map.put(get(kind), "pin", nil))

  @doc """
  The server looked for the newest release of `piece`: `{:ok, version}`
  or `{:error, text}`. A version is kept as the newest release; an error
  only says the look failed, and the release known before stays.
  """
  def released(piece, result) when piece in @pieces do
    now = System.os_time(:second)
    e = Map.put(get(piece), "checked", now)

    case result do
      # As the maker says it, even when older: a release it pulled is
      # gone back from with it.
      {:ok, v} when is_binary(v) ->
        put(piece, Map.merge(e, %{"latest" => v, "error" => nil}))

      {:error, text} when is_binary(text) ->
        put(piece, Map.put(e, "error", text))
    end
  end

  @doc """
  A machine has `version` of `kind`, newer than every held one, before the
  server has looked for any release itself (a server that cannot reach the
  makers): it is taken as the newest release, so a hold does not last for
  ever. Answers whether it moved the version.
  """
  def seen(kind, version) when kind in @kinds and is_binary(version) do
    e = get(kind)
    held = e["held"] || []

    if e["latest"] == nil and held != [] and Enum.all?(held, &older?(&1, version)) do
      put(kind, Map.put(e, "latest", version))
      true
    else
      false
    end
  end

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
  An agent of `kind` did not come up on `version` (nil when not known):

    * `{:held, to}`: `version` is held back for every machine, and they go
      back to `to`, the newest that worked and is not held (or already
      had, for another agent ending on a version already held);
    * `:released`: `version` is the one every machine went back to, and it
      did not start either, so the version was not the problem: what was
      held is let go again;
    * `:none`: nothing to change (a pin an owner chose, or nothing older
      that worked to go back to).
  """
  def hold(kind, version) when kind in @kinds do
    e = get(kind)
    held = e["held"] || []
    now = fleet(kind)

    cond do
      is_binary(e["pin"]) ->
        :none

      version == nil ->
        :none

      version in held ->
        if now && now != version, do: {:held, now}, else: :none

      # The version gone back to (older than one held) did not start either.
      version == now and Enum.any?(held, &older?(version, &1)) ->
        put(kind, Map.put(e, "held", []))
        :released

      true ->
        to = Enum.find(e["good"] || [], &(&1 not in held and older?(&1, version)))

        if to do
          put(kind, Map.put(e, "held", newest_first([version | held])))
          {:held, fleet(kind)}
        else
          :none
        end
    end
  end

  @doc "Take back a hold on `version`: it was not the version's fault."
  def unhold(kind, version) when kind in @kinds do
    e = get(kind)
    put(kind, Map.put(e, "held", List.delete(e["held"] || [], version)))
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
