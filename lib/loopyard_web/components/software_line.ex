defmodule LoopyardWeb.SoftwareLine do
  @moduledoc """
  A machine's software in one line: what is happening to it in plain
  words, then its kernel's build and the software it runs, and at most one
  thing to press. One line for both ways a machine is brought up to date:

    * its **program** replaced (a runner with no kernel, or a kernel that
      is not this server's: the runner's "update" fact,
      `LoopyardRunner.Upgrade`), which says first while it goes on;
    * its **bundle** taken over the kernel link (`Loopyard.Kernels`), the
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
  import LoopyardWeb.UI.Look, only: [tone_class: 1, quiet_class: 0]
  import LoopyardWeb.UI, only: [button: 1]

  @doc """
  What to say: `%{line, tone, action, confirm, detail}`, or nil.
  `kernel` is `Loopyard.Kernels.get/1`'s (or nil), `update` the runner's
  "update" fact (or nil), `bundle` this server's (`Loopyard.Bundle.current/0`),
  `server` what this Loopyard is called, `name` the machine's; `ports?`
  false when its attached runner cannot carry ports; `kept` how many of
  its agents run on through a switch.
  """
  def words(kernel, update, bundle, server, name, ports? \\ true, kept \\ 0) do
    program = program(update, name, kept)
    detail = kernel && detail(kernel, bundle)

    cond do
      program -> Map.put(program, :detail, detail)
      kernel -> kernel |> kernel_words(bundle, server, name, kept) |> Map.put(:detail, detail)
      not ports? -> Map.put(no_ports(name), :detail, nil)
      true -> nil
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

    %{
      say("Update ready, waiting for #{asks} on #{name}")
      | action: {"now", "Update now"},
        confirm:
          "Update now? Its agents keep running, but a request still waiting for an answer " <>
            "is cut and must be asked again."
    }
  end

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

  # --- the bundle, over the kernel link ---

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
        %{waiting(nil, name) | line: "#{label.(hash)} is ready, waiting for its agents to finish"}

      {:trial, hash} ->
        say("Starting #{label.(hash)}" <> kept_running(kept))

      {:good, hash} ->
        say("Running #{label.(hash)}")

      {:rolled_back, _from, to, why} when is_binary(to) ->
        %{say("Went back to #{label.(to)}: #{why}", :warn) | action: {"retry", "Try again"}}

      {:rolled_back, from, nil, why} ->
        %{say("Stopped #{label.(from)}: #{why}", :warn) | action: {"retry", "Try again"}}

      {:refused, hash, :wrong_runtime, reason} ->
        say("Did not take #{label.(hash)}: #{reason}", :warn)

      {:refused, hash, _why, reason} ->
        %{say("Did not take #{label.(hash)}: #{reason}", :warn) | action: {"retry", "Try again"}}

      nil when is_binary(running) and kernel.state == :trial ->
        say("Starting #{label.(running)}" <> kept_running(kept))

      nil when is_binary(running) ->
        say("Running #{label.(running)}")

      nil ->
        say("Checked in")
    end
  end

  defp waiting(n, name) do
    agents =
      case n do
        nil -> "the agents"
        1 -> "1 agent"
        n -> "#{n} agents"
      end

    %{
      say("Update ready, waiting for #{agents}")
      | action: {"now", "Update now"},
        confirm:
          if(n == 1,
            do:
              "Update now? The agent running on #{name} will be stopped. It keeps its " <>
                "conversation and starts again with its next message.",
            else:
              "Update now? The #{if n, do: agents, else: "agents"} running on #{name} will be " <>
                "stopped. Each keeps its conversation and starts again with its next message."
          )
    }
  end

  defp say(line, tone \\ nil), do: %{line: line, tone: tone, action: nil, confirm: nil}

  # Its kernel's build, and the software it runs.
  defp detail(%{about: about, running: running}, bundle) do
    [
      is_map(about) && is_binary(about["build"]) &&
        "Kernel " <> String.slice(about["build"], 0, 8),
      is_binary(running) && "software " <> label(running, bundle)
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

  attr :id, :string, required: true, doc: "the machine's id"
  attr :words, :map, required: true, doc: "`words/7`'s"
  attr :owner?, :boolean, required: true

  @doc "The line, its detail and its one action, for a machine's own page."
  def block(assigns) do
    ~H"""
    <div id="machine-update" class="max-w-2xl space-y-near px-mid pt-major">
      <p id="machine-update-line" class={["text-body", tone_class(@words.tone)]}>{@words.line}</p>
      <p :if={@words.detail} id="machine-software" class={["text-meta", quiet_class()]}>
        {@words.detail}
      </p>
      <.button
        :if={@owner? and @words.action}
        id="machine-update-action"
        phx-click="update"
        phx-value-id={@id}
        phx-value-how={elem(@words.action, 0)}
        data-confirm={@words.confirm}
      >
        {elem(@words.action, 1)}
      </.button>
    </div>
    """
  end
end
