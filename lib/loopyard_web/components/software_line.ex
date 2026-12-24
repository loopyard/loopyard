defmodule LoopyardWeb.SoftwareLine do
  @moduledoc """
  A machine's software in one line: what is happening to it in plain
  words, then its kernel's build and the software it runs, and at most one
  thing to press. One line for both ways a machine is brought up to date:

    * its **program** replaced (a runner with no kernel, or a kernel that
      is not this server's: the runner's "update" fact,
      `LoopyardRunner.Upgrade`), which says first while it goes on;
    * its **layers** taken over the kernel link (`Loopyard.Kernels`), the
      way runner code changes on every build.

  Calm: grey at rest, the warn tone only when it went back or would not
  take what it was given. While it switches, its agents that a keeper
  holds run on through it (`LoopyardRunner.Keeper`), and the line says so
  then, and only then. A machine with neither says nothing, unless its
  runner cannot carry its agents' ports (its Tether is from before
  streams) and nothing is bringing it up to date: then it says how it
  gets there, as a forwarded port of it sends people here to find out.
  """
  use Phoenix.Component
  import LoopyardWeb.UI.Look, only: [tone_class: 1]

  @doc """
  What to say: `%{line, tone, action, confirm, detail}` (and `rest: true`
  when nothing is on the move, `running: true` when it rests on a bundle
  it runs), or nil. The Machines pages show it
  through `LoopyardWeb.UpdateLine`, which owns the one thing to press.
  `kernel` is `Loopyard.Kernels.get/1`'s (or nil), `update` the runner's
  "update" fact (or nil), `bundle` this server's (`Loopyard.Bundle.current/0`),
  `server` what this Loopyard is called, `name` the machine's; `ports?`
  false when its attached runner cannot carry ports; `kept` how many of
  its agents run on through a switch; `standing` what its runner says of the
  boot layer under it (`LoopyardRunner.UnderKernel.standing/0`, or nil),
  which says why the kernel link is not up while it is not.
  """
  def words(kernel, update, bundle, server, name, ports? \\ true, kept \\ 0, standing \\ nil) do
    program = program(update, name, kept)
    detail = kernel && detail(kernel, bundle)

    cond do
      program ->
        Map.put(program, :detail, detail)

      not linked?(kernel) and trying(standing) ->
        trying(standing) |> say() |> Map.put(:detail, detail)

      not linked?(kernel) and unheard(standing) ->
        Map.put(waits_for(server, standing), :detail, detail)

      kernel ->
        kernel |> kernel_words(bundle, server, name, kept) |> Map.put(:detail, detail)

      not ports? ->
        Map.put(no_ports(name), :detail, nil)

      true ->
        nil
    end
  end

  @doc """
  A machine switching to `build`, its runner stopped to start it, with
  `kept` agents running on through it: one line.
  """
  def updating(build, kept), do: "Updating to #{build}" <> kept_running(kept) <> "."

  # Said while a switch goes on, and only when agents do run on through it.
  defp kept_running(1), do: ", its agent kept running"
  defp kept_running(n) when is_integer(n) and n > 1, do: ", its #{n} agents kept running"
  defp kept_running(_), do: ""

  # A runner from before builds were taken over the link: nothing is
  # offered to it, and it moves only when set up again.
  defp no_ports(name),
    do:
      say(
        "#{name} runs an older Loopyard, so its agents' ports cannot open. " <>
          "Run the command under Set up again on it."
      )

  # --- the program, replaced (`LoopyardRunner.Upgrade`) ---

  defp program(%{"state" => state, "build" => build} = u, _name, kept)
       when state in ["asked", "switching", "trying"],
       do: say("Updating to #{build}" <> kept_running(max(kept, as_count(u["kept"]))))

  defp program(%{"state" => "taking", "build" => build} = u, _name, _kept) do
    done =
      with done when is_integer(done) <- u["done"],
           size when is_integer(size) and size > 0 <- u["size"],
           do: " (#{min(div(done * 100, size), 100)}%)",
           else: (_ -> "")

    say("Updating to #{build}#{done}")
  end

  defp program(%{"state" => "waiting", "agents" => n}, name, _kept)
       when is_integer(n) and n > 0,
       do: waiting(n, name)

  # Every agent runs on through it; one waits for a person's answer, which
  # stopping now would cut.
  defp program(%{"state" => "waiting", "asking" => n}, name, _kept)
       when is_integer(n) and n > 0 do
    asks = if n == 1, do: "an answer to a request", else: "answers to #{n} requests"

    %{say("Update ready, waiting for #{asks} on #{name}") | action: {"now", "Update"}}
  end

  # A folder on its way to or from it, which stopping now would cut.
  defp program(%{"state" => "waiting", "moves" => n}, name, _kept)
       when is_integer(n) and n > 0,
       do: say("Update ready, waiting for an agent's move on #{name}")

  defp program(%{"state" => "ready"}, name, _kept),
    do: say("Update ready. #{name} takes it the next time its runner is started.")

  defp program(%{"state" => "failed"} = u, _name, _kept) do
    back = if u["went_back"] == true, do: "went back to", else: "still on"
    reason = if is_binary(u["reason"]), do: ": " <> u["reason"], else: ""

    %{
      say("Update failed, #{back} #{u["from"] || "the build before"}#{reason}", :warn)
      | action: {"retry", "Try again"}
    }
  end

  defp program(_update, _name, _kept), do: nil

  defp as_count(n) when is_integer(n) and n > 0, do: n
  defp as_count(_), do: 0

  # --- the layers, over the kernel link ---

  defp linked?(%{connected: true}), do: true
  defp linked?(_), do: false

  # What its boot layer tries while the kernel link is not up, which it says
  # over the machine link: it may be the link's own new code that is tried.
  defp trying(%{"stack" => %{"what" => what, "stack" => id} = stack})
       when what in ["trying", "loading"] and is_binary(id) and byte_size(id) >= 8 do
    name = stack["name"]

    "Trying " <>
      if(is_binary(name), do: "#{String.slice(name, 0, 64)} (#{short(id)})", else: short(id))
  end

  defp trying(_), do: nil

  # Why the kernel link is not up, as the machine says it over the machine
  # link: what each address answered. Nil when it does not say.
  defp unheard(%{"link" => %{"up" => false, "why" => why}}) when is_binary(why) and why != "",
    do: String.slice(why, 0, 300)

  defp unheard(_), do: nil

  defp waits_for(server, standing),
    do: say("Waiting to hear from #{server} (#{unheard(standing)})")

  defp kernel_words(%{connected: false}, _bundle, server, _name, _kept),
    do: say("Waiting to hear from #{server}")

  defp kernel_words(%{step: step, running: running} = kernel, bundle, _server, name, kept) do
    label = &label(&1, bundle)

    case step do
      {:fetching, _hash, have, of} ->
        say("Getting the software, #{have} of #{of}")

      {step, _hash} when step in [:verifying, :loading] ->
        say("Loading" <> kept_running(kept))

      {:waiting, hash} ->
        # What it waits for, as the machine itself says it.
        why =
          if is_binary(kernel[:waits]),
            do: "waiting: #{kernel.waits}",
            else: "waiting for its agents to finish"

        %{waiting(nil, name) | line: "#{label.(hash)} is ready, #{why}"}

      {:trial, hash} ->
        say("Trying #{label.(hash)}" <> kept_running(kept))

      {:good, hash} ->
        running("Running #{label.(hash)}")

      # What it went back to is what the server offers now (the bundle it
      # went back from is no longer offered: a deploy put it right): it is
      # at rest on the right one, and what happened before is not news.
      {:rolled_back, _from, to, _why}
      when is_binary(to) and to == running and is_map(bundle) and
             :erlang.map_get(:hash, bundle) == to ->
        running("Running #{label.(to)}")

      {:rolled_back, from, to, why} ->
        %{say(went_back(from, to, why, label), :warn) | action: {"retry", "Try again"}}

      {:refused, hash, :wrong_runtime, reason} ->
        say("Did not take #{label.(hash)}: #{reason}", :warn)

      # Offered again what it went back from, it says no again: what
      # happened is still that it went back.
      {:refused, hash, :already_failed, reason} ->
        line =
          case went_back(kernel[:history], hash) do
            %{step: {_, from, to, why}} -> went_back(from, to, why, label)
            nil -> "Did not take #{label.(hash)}: #{reason}"
          end

        %{say(line, :warn) | action: {"retry", "Try again"}}

      {:refused, hash, _why, reason} ->
        %{say("Did not take #{label.(hash)}: #{reason}", :warn) | action: {"retry", "Try again"}}

      nil when is_binary(running) and kernel.state == :trial ->
        say("Trying #{label.(running)}" <> kept_running(kept))

      nil when is_binary(running) ->
        running("Running #{label.(running)}")

      nil ->
        rest("Checked in")
    end
  end

  defp went_back(history, id) when is_list(history),
    do: Enum.find(history, &match?(%{step: {:rolled_back, ^id, _, _}}, &1))

  defp went_back(_history, _id), do: nil

  defp went_back(from, nil, why, label),
    do: "Went back from #{label.(from)}, and runs nothing: #{why}"

  defp went_back(from, to, why, label),
    do: "Went back from #{label.(from)} to #{label.(to)}: #{why}"

  @doc """
  What its boot layer did lately, newest first, as `{words, at}` (`at` in
  milliseconds): each stack taken, waited for, tried and gone back from,
  and what was changed on its disk for one, or put back
  (`Keel.Mothership.Book`'s history). At most `n`; none for a machine
  with nothing more to tell than that it runs what it runs.
  """
  def history(kernel, bundle, n \\ 6)

  def history(%{history: [_ | _] = steps}, bundle, n) do
    label = &label(&1, bundle)

    lines =
      for %{step: step, at: at} <- steps,
          not again?(step, steps),
          words = step_words(step, label),
          do: {words, at}

    if length(lines) > 1, do: Enum.take(lines, n), else: []
  end

  def history(_kernel, _bundle, _n), do: []

  defp again?({:refused, id, :already_failed, _}, steps), do: went_back(steps, id) != nil
  defp again?(_step, _steps), do: false

  defp step_words({:waiting, id}, label), do: "#{label.(id)} came, and waited"
  defp step_words({:trial, id}, label), do: "Tried #{label.(id)}"
  defp step_words({:good, id}, label), do: "#{label.(id)} works"

  defp step_words({:migrated, id, what}, label),
    do: "Changed what is on its disk for #{label.(id)}: #{what}"

  defp step_words({:undone, id, what}, label),
    do: "Put back what #{label.(id)} changed on its disk: #{what}"

  defp step_words({:rolled_back, from, to, why}, label), do: went_back(from, to, why, label)

  defp step_words({:refused, id, _why, reason}, label),
    do: "Did not take #{label.(id)}: #{reason}"

  defp step_words(_step, _label), do: nil

  # Waiting for its agents: what `LoopyardWeb.UpdateLine` turns into Behind,
  # with Update to press (`Loopyard.Updates` drains them first).
  defp waiting(n, _name) do
    agents =
      case n do
        nil -> "the agents"
        1 -> "1 agent"
        n -> "#{n} agents"
      end

    %{say("Update ready, waiting for #{agents}") | action: {"now", "Update"}}
  end

  # At rest on what it runs: nothing is on the move.
  defp rest(line), do: Map.put(say(line), :rest, true)

  # At rest and running a bundle. Which one is the detail's to say: where
  # the machine is linked and has nothing to take, its line is the words
  # every machine has for that (`LoopyardWeb.UpdateLine`, "Up to date").
  defp running(line), do: Map.put(rest(line), :running, true)

  defp say(line, tone \\ nil), do: %{line: line, tone: tone, action: nil, confirm: nil}

  # Its kernel's build, and the software it runs.
  defp detail(%{about: about, running: running} = kernel, bundle) do
    [
      is_map(about) && is_binary(about["build"]) &&
        "Kernel " <> String.slice(about["build"], 0, 8),
      is_binary(running) && "software " <> label(running, bundle),
      # The format of what it keeps on disk, once one was changed.
      is_binary(kernel[:numbers]) && kernel.numbers =~ ~r/ (?!1\b)\d/ &&
        "format of what it keeps: " <> kernel.numbers
    ]
    |> Enum.filter(& &1)
    |> Enum.join(" · ")
    |> then(&if(&1 == "", do: nil, else: &1))
  end

  # A bundle by its name when it is this server's, else by its hash's start.
  defp label(hash, %{hash: hash, name: name}), do: "#{name} (#{short(hash)})"
  defp label(hash, _bundle), do: short(hash)

  defp short(hash), do: binary_part(hash, 0, 8)

  attr :words, :map, required: true, doc: "`words/7`'s"

  @doc "The line alone, inline, for a row in the list of machines."
  def line(assigns) do
    ~H"""
    <span data-software-line class={@words.tone && tone_class(@words.tone)}>{@words.line}</span>
    """
  end
end
