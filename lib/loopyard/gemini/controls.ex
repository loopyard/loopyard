defmodule Loopyard.Gemini.Controls do
  @behaviour Loopyard.Inference.Controls
  alias Loopyard.Inference.{Controls, Protocol}

  @modes %{
    "default" => {"Default", "Ask before edits and commands.", nil},
    "plan" => {"Plan", "Plan before making changes.", nil},
    "accept-edits" =>
      {"Accept edits", "Edit files in the folder without asking.",
       "Let Gemini edit files without asking each time?"}
  }

  @impl true
  def observe(caps, _event), do: caps

  @impl true
  def choices(%{"controls" => %{"mode" => %{"value" => now, "options" => options}}}, _)
      when is_list(options) do
    choices =
      for %{"value" => value} <- options,
          {name, hint, confirm} <- List.wrap(@modes[value]),
          do: Controls.option(value, name, hint, confirm)

    List.wrap(Controls.field("mode", "Permissions", now, choices))
  end

  def choices(_, _), do: []

  @impl true
  def request(key, value),
    do: Protocol.request("set_session_option", %{"key" => key, "value" => value})
end
