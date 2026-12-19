defmodule Loopyard.Claude.Controls do
  @behaviour Loopyard.Inference.Controls
  alias Loopyard.Inference.{Controls, Protocol}

  @impl true
  def observe(caps, %{
        "type" => "control_response",
        "response" => %{"subtype" => "success", "response" => %{} = body}
      }) do
    caps
    |> put_mode(body["current_permission_mode"] || body["mode"])
    |> speed(body)
  end

  def observe(caps, %{"type" => "system", "subtype" => kind} = event)
      when kind in ["init", "status"] do
    caps |> put_mode(event["permissionMode"]) |> speed(event)
  end

  def observe(caps, _), do: caps

  defp put_mode(caps, mode) when is_binary(mode), do: Map.put(caps, "permission", mode)
  defp put_mode(caps, _), do: caps

  defp speed(caps, event) do
    caps =
      if Map.has_key?(event, "fast_mode_disabled_reason") or is_list(event["models"]),
        do: Map.put(caps, "speed_available", event["fast_mode_disabled_reason"] in [nil, ""]),
        else: caps

    case event do
      %{"fast_mode_state" => speed} when speed in ["off", "on"] ->
        Map.put(caps, "speed", speed)

      %{"effective" => %{"fastMode" => enabled}} when is_boolean(enabled) ->
        Map.put(caps, "speed", if(enabled, do: "on", else: "off"))

      _ ->
        caps
    end
  end

  @impl true
  def choices(caps, model) do
    permissions =
      Controls.field("permission", "Permissions", caps["permission"], [
        Controls.option(
          "default",
          "Default",
          "Ask before making changes.",
          "Leave the current mode and use Claude’s default permission rules?"
        ),
        Controls.option("plan", "Plan", "Explore and plan before making changes."),
        Controls.option(
          "acceptEdits",
          "Accept edits",
          "Allow file edits without asking each time.",
          "Let Claude edit files without asking each time?"
        )
      ])

    speed =
      if caps["speed_available"] == true and model[:fast] == true do
        Controls.field("speed", "Speed", caps["speed"], [
          Controls.option("off", "Standard", "Normal usage."),
          Controls.option(
            "on",
            "Fast",
            "Increased usage.",
            "Use Fast for this session? It increases usage."
          )
        ])
      end

    Enum.reject([permissions, speed], &is_nil/1)
  end

  @impl true
  def request("permission", value),
    do: Protocol.request("set_permission_mode", %{"mode" => value})

  # apply_flag_settings acknowledges the write with an empty success.
  # Ask the CLI what took effect before showing the new speed.
  def request("speed", value) do
    request =
      Protocol.request("apply_flag_settings", %{"settings" => %{"fastMode" => value == "on"}})

    {:read_back, request}
  end
end
