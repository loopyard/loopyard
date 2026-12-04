defmodule LoopyardWeb.UI.Words do
  @moduledoc "How facts are worded: times, sizes, money, limits, what a task is."

  @doc "Agents under their group label; the ones without a group come first."
  def by_group(agents) do
    agents
    |> Enum.group_by(&(&1.group || ""))
    |> Enum.sort_by(fn {group, _} -> {group != "", String.downcase(group)} end)
  end

  @doc "What a task is, in a word or two."
  def task_kind(%{agent: false}), do: "Background command"
  def task_kind(%{type: type}) when is_binary(type), do: "Sub-agent (#{type})"
  def task_kind(_), do: "Sub-agent"

  @doc "How a task stands: the word and its tone."
  def task_words(%{status: "running"}), do: {"Running", :live}
  def task_words(%{status: "pending"}), do: {"Starting", :live}
  def task_words(%{status: "completed"}), do: {"Done", :good}
  def task_words(%{status: "failed"}), do: {"Failed", :bad}
  def task_words(%{status: status}) when status in ["killed", "stopped"], do: {"Stopped", :quiet}
  def task_words(_), do: {"Over", :quiet}

  @doc "A share as a whole percent, 0 to 100."
  def percent(used), do: used |> Kernel.*(100) |> round() |> min(100) |> max(0)

  @doc "An account's fullest limit window, as `74% of the week`, or nil."
  def usage(nil), do: nil

  def usage(account) do
    case Loopyard.Accounts.windows(account) do
      [%{name: name, used: used} | _] -> "#{round(used * 100)}% of #{window_name(name)}"
      [] -> nil
    end
  end

  def window_name("seven_day"), do: "the week"
  def window_name("five_hour"), do: "5 hours"
  def window_name("seven_day_opus"), do: "the week (Opus)"
  def window_name("seven_day_sonnet"), do: "the week (Sonnet)"
  def window_name(other), do: String.replace(other, "_", " ")

  @doc "When a limit window resets, as `in 3 h` or `in 2 d`."
  def until(unix_seconds) when is_integer(unix_seconds) do
    case unix_seconds - System.system_time(:second) do
      s when s <= 0 -> "now"
      s when s < 3_600 -> "in #{div(s, 60) + 1} min"
      s when s < 172_800 -> "in #{div(s, 3_600) + 1} h"
      s -> "in #{div(s, 86_400)} d"
    end
  end

  def until(_), do: nil

  @doc "How long ago a time in milliseconds was."
  def ago(nil), do: nil

  def ago(ms) do
    case div(Loopyard.now() - ms, 1000) do
      s when s < 60 -> "just now"
      s when s < 3_600 -> "#{div(s, 60)} min ago"
      s when s < 86_400 -> "#{div(s, 3_600)} h ago"
      s -> "#{div(s, 86_400)} d ago"
    end
  end

  @doc "A folder, short enough for a row: the last two parts."
  def short_folder(nil), do: ""
  def short_folder(folder), do: folder |> Path.split() |> Enum.take(-2) |> Path.join()

  @doc "How full the context is, as `12% context`, or nil."
  def context(%{context: used, window: window})
      when is_integer(used) and is_integer(window) and window > 0,
      do: "#{round(used / window * 100)}% context"

  def context(_), do: nil

  @doc "A length of time in seconds, as `40 s`, `12 min`, `3 h` or `2 d`."
  def lasting(seconds) when is_integer(seconds) do
    case max(seconds, 0) do
      s when s < 60 -> "#{s} s"
      s when s < 3_600 -> "#{div(s, 60)} min"
      s when s < 172_800 -> "#{div(s, 3_600)} h"
      s -> "#{div(s, 86_400)} d"
    end
  end

  @doc "Dollars, as `$0.33`. Anything real under a cent is said so, not rounded to nothing."
  def money(usd) when is_number(usd) do
    cond do
      usd <= 0 -> "$0.00"
      usd < 0.005 -> "under $0.01"
      usd < 100 -> "$" <> :erlang.float_to_binary(usd / 1, decimals: 2)
      true -> "$#{round(usd)}"
    end
  end

  @doc "A large count, as `840`, `12k` or `1.2M`."
  def count(n) when is_integer(n) do
    cond do
      n < 1_000 -> "#{n}"
      n < 999_500 -> "#{round(n / 1_000)}k"
      true -> "#{Float.round(n / 1_000_000, 1)}M"
    end
  end

  @doc "Memory given in kilobytes, as `412 MB` or `1.4 GB`, or nil."
  def memory(kb) when is_integer(kb) and kb >= 1_048_576,
    do: "#{Float.round(kb / 1_048_576, 1)} GB"

  def memory(kb) when is_integer(kb) and kb > 0, do: "#{div(kb, 1024)} MB"
  def memory(_), do: nil

  @doc """
  A machine's latest report in a line: `4 running · 1.4 GB · load 3 on 10
  cores`. A load figure means nothing without the cores it is spread over.
  """
  def vitals(%{"procs" => procs} = vitals, facts) do
    load =
      case {vitals["load"], facts["cores"]} do
        {[one | _], cores} when is_number(one) and is_integer(cores) ->
          "load #{round(one)} on #{cores} cores"

        {[one | _], _} when is_number(one) ->
          "load #{round(one)}"

        _ ->
          nil
      end

    [
      "#{Enum.count(procs, &(&1["exited"] == false))} running",
      memory(Enum.sum(for %{"rss_kb" => kb} <- procs, is_integer(kb), do: kb)),
      load
    ]
    |> Enum.filter(& &1)
    |> Enum.join(" · ")
  end

  def vitals(_vitals, _facts), do: nil

  @doc "A process in a word and its tone, from a Fleet row (with `fleet_at`)."
  def process_state(%{health: :offline}), do: {"Machine offline", :bad}
  def process_state(%{health: :none}), do: {"Not running", :quiet}
  def process_state(%{health: :unreported}), do: {"Running", :quiet}
  def process_state(%{health: {:quiet, seconds}}), do: {"Quiet for #{lasting(seconds)}", :warn}

  def process_state(%{health: :ok, proc: proc, fleet_at: now}) do
    case proc["started_at"] do
      at when is_integer(at) -> {"Up #{lasting(div(now, 1000) - at)}", :good}
      _ -> {"Up", :good}
    end
  end

  @doc "A process's particulars in a line, or nil."
  def process_line(%{proc: nil, health: :none}), do: "Starts when needed"
  def process_line(%{proc: nil, health: :unreported}), do: "No report from its machine yet"
  def process_line(%{proc: nil}), do: nil

  def process_line(%{proc: proc}) do
    children =
      case proc["children"] do
        1 -> "1 child process"
        n when is_integer(n) and n > 1 -> "#{n} child processes"
        _ -> nil
      end

    ["pid #{proc["os_pid"]}", memory(proc["rss_kb"]), children]
    |> Enum.filter(& &1)
    |> Enum.join(" · ")
  end
end
