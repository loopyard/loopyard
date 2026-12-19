defmodule Loopyard.Health do
  @moduledoc """
  How the fleet is doing, told to an agent: the week's inference, each
  machine's CPU, memory and disk, and what the other agents are doing.

  Two ways, both kept short so they cost an agent little:

  - `summary/1`, the answer to its `health` tool, asked when it wonders
    (before a large build, a download, a long run). A few lines.
  - `alarms/1`, a line Loopyard has crossed for it (its machine's disk
    running out). Each is told once, with
    the person's next message, and again only after it has cleared and come
    back (`Loopyard.Agents.Server`).

  Loopyard says what the figures are; the agent, which knows what it is
  doing, says what they mean.
  """

  alias Loopyard.{Accounts, Agents, Machines, Vitals}

  @gb 1_048_576

  @doc "The fleet in a few lines, for `agent`: its own machine and account marked."
  def summary(agent, now \\ System.os_time(:second)) do
    [fn -> week(agent, now) end, fn -> machines(agent) end, fn -> agents(agent) end]
    |> Enum.map(&safely(&1, nil))
    |> List.flatten()
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n")
  end

  # Asked from an agent's own server, before the person's message goes:
  # figures that cannot be read are left out, never a crash there.
  defp safely(fun, otherwise) do
    fun.()
  rescue
    error ->
      require Logger
      Logger.warning("health: " <> Exception.message(error))
      otherwise
  end

  @doc """
  What is past a line for `agent` now: `[{key, words}]`, a key the same for
  as long as it stays past it: its machine's disk under 50 GB free, or 20.
  Not its account's week: told with every message after each restart, it
  reached the person as chatter, and the week is on every screen already.
  """
  def alarms(agent, now \\ System.os_time(:second)),
    do: safely(fn -> read_alarms(agent, now) end, [])

  defp read_alarms(agent, _now) do
    disk =
      with %{} = machine <- Machines.get(agent.machine_id),
           %{} = v <- Vitals.machine(machine.id),
           tone when tone != nil <- Vitals.disk_tone(v) do
        [
          {{:disk, machine.id, tone},
           "#{name(machine)}'s disk has #{gb(v.disk_free_kb)} free" <>
             if(tone == :bad,
               do: ": agents and builds stop when it fills.",
               else: ", and is running low."
             ) <> " If what you are doing fills it, clear what you no longer need of your own."}
        ]
      else
        _ -> []
      end

    disk
  end

  @doc "The alarms as one note for Claude, or nil when there are none."
  def note([]), do: nil

  def note(alarms),
    do:
      "Loopyard: " <>
        Enum.map_join(alarms, " ", &elem(&1, 1)) <>
        " Its health tool tells you more when you need it. This is for you:" <>
        " act on it if it changes what you do, and do not pass it on to the person."

  defp week(agent, now) do
    accounts = Accounts.list()

    parts =
      for a <- accounts, used = week_used(a), is_number(used), do: {a, used}

    case parts do
      [] ->
        nil

      parts ->
        across = Enum.sum(Enum.map(parts, &elem(&1, 1))) / length(parts)

        own =
          Enum.find_value(parts, fn {a, used} ->
            if a.id == agent.account_id,
              do: "; yours (#{a.name}) #{pct(used)}" <> resets(a, now)
          end)

        "Inference: #{pct(across)} of the week used across #{length(parts)} " <>
          if(length(parts) == 1, do: "account", else: "accounts") <> (own || "") <> "."
    end
  end

  defp machines(agent) do
    for %{machine: m} <- Machines.list() do
      v = Vitals.machine(m.id)
      mark = if m.id == agent.machine_id, do: " (yours)", else: ""

      figures =
        if v do
          [
            is_integer(v[:cpus]) and v.cpus > 0 and is_number(v[:cpu]) and
              "CPU #{pct(v.cpu / 100 / v.cpus)}",
            is_number(v[:mem_total_kb]) && v.mem_total_kb > 0 && is_number(v[:mem_used_kb]) &&
              "memory #{pct(v.mem_used_kb / v.mem_total_kb)}",
            Vitals.disk_used(v) &&
              "disk #{pct(Vitals.disk_used(v))} (#{gb(v.disk_free_kb)} free)"
          ]
          |> Enum.filter(&is_binary/1)
          |> Enum.join(", ")
        else
          "offline"
        end

      "#{name(m)}#{mark}: #{figures}."
    end
  end

  defp agents(agent) do
    working =
      for a <- Agents.list(),
          a.id != agent.id,
          Agents.status(a)[:phase] in [:working, :starting],
          do: a.name

    case working do
      [] -> "No other agent is working."
      names -> "Also working: " <> Enum.join(names, ", ") <> "."
    end
  end

  @doc """
  The other agents, one line each, for `agent`'s `list_agents` tool: name,
  group, folder, machine, and its state, with what it is doing while it
  works. Nothing of any conversation: enough to tell which agent a message
  was meant for, and to name it to the person.
  """
  def others(agent) do
    machines = Map.new(Machines.list(), fn %{machine: m} -> {m.id, name(m)} end)

    lines =
      for a <- Agents.list(), a.id != agent.id do
        status = safely(fn -> Agents.status(a) end, %{}) || %{}

        where =
          [a.folder, machines[a.machine_id] && "on " <> machines[a.machine_id]]
          |> Enum.filter(&is_binary/1)
          |> Enum.join(" ")

        "- #{a.name}" <>
          if(is_binary(a.group) and a.group != "", do: " (#{a.group})", else: "") <>
          if(where != "", do: ", " <> where, else: "") <> ": " <> state(status) <> ". ID #{a.id}."
      end

    case lines do
      [] -> "No other agents."
      lines -> Enum.join(lines, "\n")
    end
  end

  defp state(%{waiting: true}), do: "needs the person"

  defp state(%{phase: phase} = status) when phase in [:working, :starting] do
    case status[:doing] do
      doing when is_binary(doing) and doing != "" -> "working, " <> String.slice(doing, 0, 80)
      _ -> "working"
    end
  end

  defp state(%{phase: :ready}), do: "ready"
  defp state(_), do: "idle"

  defp week_used(account) do
    if Accounts.out?(account) do
      1.0
    else
      case Enum.find(Accounts.windows(account), &(&1.name == "seven_day")) do
        %{used: used} when is_number(used) -> min(max(used, 0.0), 1.0)
        _ -> nil
      end
    end
  end

  defp resets(account, now) do
    case Enum.find(Accounts.windows(account), &(&1.name == "seven_day")) do
      %{resets_at: at} when is_integer(at) and at > now -> ", resets in " <> span(at - now)
      _ -> ""
    end
  end

  defp span(s) when s < 3600, do: "under an hour"
  defp span(s) when s < 2 * 86_400, do: "#{div(s, 3600)} hours"
  defp span(s), do: "#{div(s, 86_400)} days"

  defp pct(share), do: "#{round(share * 100)}%"

  defp gb(kb) when is_number(kb) and kb >= 10 * @gb, do: "#{round(kb / @gb)} GB"
  defp gb(kb) when is_number(kb), do: "#{Float.round(kb / @gb, 1)} GB"

  defp name(machine), do: machine.name || machine.id
end
