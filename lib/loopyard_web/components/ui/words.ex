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

  @doc """
  The same, to be read: a little used is `<1`, never `0`, which would say
  nothing has been.
  """
  def percent_text(used) when is_number(used) and used > 0 and used < 0.005, do: "<1"
  def percent_text(used), do: Integer.to_string(percent(used))

  @doc "An account's fullest limit window, as `74% of the week`, or nil."
  def usage(nil), do: nil

  def usage(account) do
    case Loopyard.Accounts.windows(account) do
      [%{name: name, used: used} | _] -> "#{percent_text(used)}% of #{window_name(name)}"
      [] -> nil
    end
  end

  def window_name("seven_day"), do: "the week"
  def window_name("five_hour"), do: "5 hours"
  def window_name("seven_day_opus"), do: "the week (Opus)"
  def window_name("seven_day_sonnet"), do: "the week (Sonnet)"
  # The usage credit an account may spend past its plan (billed in dollars;
  # Claude reports only how much of it is used).
  def window_name("seven_day_overage_included"), do: "credit"
  # A window a model has of its own, whichever model: named as the week's
  # or the five hours' with the model beside it, so a new one reads right
  # the day Claude starts reporting it.
  def window_name("seven_day_" <> model),
    do: "the week (#{model |> String.replace("_", " ") |> String.capitalize()})"

  def window_name("five_hour_" <> model),
    do: "5 hours (#{model |> String.replace("_", " ") |> String.capitalize()})"

  def window_name(other), do: String.replace(other, "_", " ")

  @doc """
  When a limit window resets, spelled out: `in 3 hours`, `in 2 days`. Words
  for time are written whole wherever there is a line to write them on;
  only `lasting/1`, set among other figures, is abbreviated.
  """
  def until(unix_seconds) when is_integer(unix_seconds) do
    case unix_seconds - System.system_time(:second) do
      s when s <= 0 -> "now"
      s when s < 3_600 -> "in " <> count(div(s, 60) + 1, "minute")
      s when s < 172_800 -> "in " <> count(div(s, 3_600) + 1, "hour")
      s -> "in " <> count(div(s, 86_400), "day")
    end
  end

  def until(_), do: nil

  @doc "How long ago a time in milliseconds was, spelled out: `3 hours ago`, `2 months ago`."
  def ago(nil), do: nil

  def ago(ms) do
    case div(Loopyard.now() - ms, 1000) do
      s when s < 60 -> "just now"
      s when s < 3_600 -> count(div(s, 60), "minute") <> " ago"
      s when s < 86_400 -> count(div(s, 3_600), "hour") <> " ago"
      s when s < 60 * 86_400 -> count(div(s, 86_400), "day") <> " ago"
      s when s < 730 * 86_400 -> count(div(s, 30 * 86_400), "month") <> " ago"
      s -> count(div(s, 365 * 86_400), "year") <> " ago"
    end
  end

  # "1 day", "3 days".
  defp count(1, word), do: "1 " <> word
  defp count(n, word), do: "#{n} #{word}s"

  @doc "How full the context is, 0 to 1, or nil before Claude has said."
  def context_used(%{context: used, window: window})
      when is_integer(used) and is_integer(window) and window > 0,
      do: used / window

  def context_used(_), do: nil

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
      true -> "$" <> thousands(round(usd))
    end
  end

  @doc "Tokens first, followed by the API equivalent when known."
  def spent_text(%{spent: spent}, span) do
    tokens = spent[:"tokens_#{span}"] || 0
    cost = api_cost(spent, span)
    if cost, do: "#{count(tokens)} tokens · #{cost}", else: "#{count(tokens)} tokens"
  end

  def api_cost(spent, span), do: format_estimate(api_estimate(spent, span))

  def api_cost(usd, missing, tokens), do: format_estimate(estimate(usd, missing, tokens))

  @doc "The displayed API amount and whether some tokens are unpriced."
  def api_estimate(spent, span) do
    estimate(spent[span] || 0, spent[:"unpriced_#{span}"] || 0, spent[:"tokens_#{span}"] || 0)
  end

  defp estimate(usd, missing, tokens) do
    if usd == 0 and missing >= tokens, do: {nil, false}, else: {"≈#{money(usd)}", missing > 0}
  end

  defp format_estimate({amount, true}), do: amount <> " (partial)"
  defp format_estimate({amount, false}), do: amount

  @doc "A whole number with its thousands marked: `2,218`, `1,204,000`."
  def thousands(n) when is_integer(n) and n < 0, do: "-" <> thousands(-n)

  def thousands(n) when is_integer(n) do
    n
    |> Integer.to_string()
    |> String.reverse()
    |> String.graphemes()
    |> Enum.chunk_every(3)
    |> Enum.join(",")
    |> String.reverse()
  end

  @doc "A large count, as `840`, `12k` or `1.2M`."
  def count(n) when is_integer(n) do
    cond do
      n < 1_000 -> "#{n}"
      n < 999_500 -> "#{round(n / 1_000)}k"
      n < 999_950_000 -> "#{Float.round(n / 1_000_000, 1)}M"
      true -> "#{Float.round(n / 1_000_000_000, 2)}B"
    end
  end

  @doc "A file's size in bytes, as `115 KB` or `1.2 MB`."
  def size(bytes) when is_integer(bytes) and bytes >= 1_000_000,
    do: "#{Float.round(bytes / 1_000_000, 1)} MB"

  def size(bytes) when is_integer(bytes) and bytes >= 1_000, do: "#{div(bytes, 1_000)} KB"
  def size(bytes) when is_integer(bytes), do: "#{bytes} B"
  def size(_), do: nil

  @doc "Bytes as they are said: `12 KB`, `1.4 MB`, or nil."
  def bytes(n) when is_integer(n) and n >= 1_000_000_000,
    do: "#{Float.round(n / 1_000_000_000, 1)} GB"

  def bytes(n) when is_integer(n) and n >= 1_000_000, do: "#{Float.round(n / 1_000_000, 1)} MB"
  def bytes(n) when is_integer(n) and n >= 1_000, do: "#{div(n, 1_000)} KB"
  def bytes(n) when is_integer(n), do: "#{n} B"
  def bytes(_), do: nil

  @doc "Bytes a second: `12 KB/s`, or nil."
  def rate(n) when is_number(n), do: bytes(round(n)) <> "/s"
  def rate(_), do: nil

  @doc "Memory given in kilobytes, as `412 MB` or `1.4 GB`, or nil."
  def memory(kb) when is_integer(kb) and kb >= 1_048_576,
    do: "#{Float.round(kb / 1_048_576, 1)} GB"

  def memory(kb) when is_integer(kb) and kb > 0, do: "#{div(kb, 1024)} MB"
  def memory(_), do: nil

  @doc """
  What a machine is, as its maker names it: `Mac mini · Apple M2 Pro`, or
  `machine_kind/1`'s words where its runner did not say its model and chip.
  Two machines of one name are told apart by it.
  """
  def machine_made(facts) do
    case [facts["model"], facts["chip"]] |> Enum.filter(&(is_binary(&1) and &1 != "")) do
      [] -> machine_kind(facts)
      made -> Enum.join(made, " · ")
    end
  end

  @doc """
  How a machine's runner is linked here, in words: `Direct, from 10.0.1.192`,
  `Through the relay`, or nil when it is this machine or not attached.
  """
  def machine_link(%{attached: true, via: :direct, facts: facts}),
    do: if(from = facts["address"], do: "Direct, from #{from}", else: "Direct")

  def machine_link(%{attached: true, via: :relayed}), do: "Through the relay"
  def machine_link(_m), do: nil

  @doc "What a machine is, from its runner's facts: `macOS · Apple silicon`."
  def machine_kind(facts) do
    os =
      case facts["os"] do
        "unix/darwin" -> "macOS"
        "unix/linux" -> "Linux"
        other -> other
      end

    chip =
      case facts["arch"] do
        "aarch64" <> _ when os == "macOS" -> "Apple silicon"
        "aarch64" <> _ -> "ARM"
        "arm" <> _ -> "ARM"
        "x86_64" <> _ -> "Intel"
        other -> other
      end

    [os, chip] |> Enum.filter(& &1) |> Enum.join(" · ")
  end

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
    ["pid #{proc["os_pid"]}", memory(Loopyard.Fleet.footprint(proc)), child_processes(proc)]
    |> Enum.filter(& &1)
    |> Enum.join(" · ")
  end

  @doc "What a process has started, as `1 child process`, or nil when none."
  def child_processes(%{"children" => 1}), do: "1 child process"
  def child_processes(%{"children" => n}) when is_integer(n) and n > 1, do: "#{n} child processes"
  def child_processes(_proc), do: nil

  @doc "A share of the processor, as `12% CPU` (a whole core is 100%), or nil."
  def cpu(%{"tree_cpu" => cpu}) when is_number(cpu), do: "#{round(cpu)}% CPU"
  def cpu(_proc), do: nil

  @doc "A count of processes, as `1 process` or `12 processes`."
  def processes(1), do: "1 process"
  def processes(n), do: "#{n} processes"

  @doc "A count of agents, as `No agents`, `1 agent` or `3 agents`."
  def agents(0), do: "No agents"
  def agents(1), do: "1 agent"
  def agents(n), do: "#{n} agents"

  @doc "The agents a person can connect through the provider chooser."
  def provider_names do
    case Enum.map(Loopyard.Inference.Providers.interactive(), & &1.name) do
      [] ->
        "an agent"

      [name] ->
        name

      names ->
        {rest, [last]} = Enum.split(names, -1)
        Enum.join(rest, ", ") <> " or " <> last
    end
  end

  @doc "The human label for a recorded model ID, or its original text when unrecognized."
  defdelegate model_name(model), to: Loopyard.Inference.Catalog, as: :name

  @doc "How an account stands, from its Fleet row's state: the word and its tone."
  def account_state(:out), do: {"At its limit", :warn}
  def account_state(:low), do: {"Running low", :warn}
  def account_state(:ok), do: {"Has room", :good}
  def account_state(:refused), do: {"Sign-in refused", :bad}
  def account_state(:unread), do: {"Read when an agent runs", :quiet}
  def account_state(_unknown), do: {"Checking…", :quiet}

  @doc "A load average, as `3` or `0.4`: a tenth only where a whole number would say nothing."
  def load_average(load) when is_number(load) and load < 10, do: "#{Float.round(load / 1, 1)}"
  def load_average(load) when is_number(load), do: "#{round(load)}"
  def load_average(_), do: nil
end
