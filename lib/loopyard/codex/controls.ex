defmodule Loopyard.Codex.Controls do
  @behaviour Loopyard.Inference.Controls
  alias Loopyard.Inference.{Controls, Protocol}

  # Accept only options whose effects we can explain before the switch.
  @controls [
    {"collaboration_mode", "Collaboration", ~w(default plan)},
    {"fast-mode", "Speed", ~w(off fast ultrafast)},
    {"mode", "Permissions", ~w(read-only workspace-write agent agent-full-access)}
  ]

  @impl true
  def observe(caps, _event), do: caps

  @impl true
  def choices(%{"controls" => controls}, _) when is_map(controls) do
    for {key, label, supported} <- @controls,
        %{"value" => current, "options" => options} when is_list(options) <- [controls[key]],
        field = Controls.field(key, label, current, choices(options, supported, key)),
        field != nil,
        do: field
  end

  def choices(_, _), do: []

  defp choices(options, supported, key) do
    for %{"name" => name, "value" => value} = option <- options,
        value in supported and is_binary(name) and name != "" do
      hint = if is_binary(option["description"]), do: String.slice(option["description"], 0, 200)
      Controls.option(value, String.slice(name, 0, 60), hint, confirm(key, value))
    end
  end

  defp confirm("mode", "agent-full-access"),
    do: "Allow Codex unrestricted access to all files and the internet for this session?"

  defp confirm("mode", "workspace-write"),
    do: "Let Codex edit workspace files without asking each time?"

  defp confirm("mode", "agent"),
    do: "Let Codex decide which actions need your review?"

  defp confirm("fast-mode", "fast"), do: "Use Fast for this session? It increases usage."

  defp confirm("fast-mode", "ultrafast"),
    do: "Use the fastest available speed for this session? It can increase usage."

  defp confirm(_, _), do: nil

  @impl true
  def request(key, value),
    do: Protocol.request("set_session_option", %{"key" => key, "value" => value})
end
