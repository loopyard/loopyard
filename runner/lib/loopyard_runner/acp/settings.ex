defmodule LoopyardRunner.Acp.Settings do
  @moduledoc "Project ACP's current configuration into the session. Snapshots may remove options."
  alias LoopyardRunner.Acp.Antigravity
  @selects ~w(fast-mode mode collaboration_mode)

  def open(t, result) do
    t = configured(t, result["configOptions"])

    case result["modes"] do
      %{"currentModeId" => mode, "availableModes" => choices} when is_list(choices) ->
        if Map.has_key?(t.controls, "mode") do
          t
        else
          options = for %{"id" => id} = item <- choices, do: Map.put(item, "value", id)
          controls = selects([%{"id" => "mode", "type" => "select", "options" => options}])
          mode_changed(%{t | controls: Map.merge(t.controls, controls), legacy_mode: true}, mode)
        end

      _ ->
        t
    end
  end

  def mode_changed(t, mode) do
    %{t | config: Map.put(t.config, "mode", mode), revision: t.revision + 1}
  end

  # A control cannot become an arbitrary write to an agent's settings.
  def option(t, key, value) do
    if is_binary(value) and Enum.any?(Map.get(t.controls, key, []), &(&1["value"] == value)) do
      if key == "mode" and t.legacy_mode, do: :mode, else: :config
    else
      :unsupported
    end
  end

  defp selects(options) do
    for %{"id" => id, "type" => "select", "options" => choices} <- options,
        id in @selects,
        is_list(choices),
        into: %{} do
      entries =
        for %{"value" => v, "name" => n} = choice <- choices,
            is_binary(v) and byte_size(v) in 1..80 and is_binary(n),
            do: %{
              "value" => v,
              "name" => String.slice(n, 0, 60),
              "description" => text(choice["description"], 200)
            }

      {id, Enum.take(entries, 16)}
    end
  end

  def commands(commands) do
    for %{"name" => name} = cmd <- Enum.take(commands, 512),
        is_binary(name) and byte_size(name) in 1..120 do
      hint =
        case cmd["input"] do
          %{"hint" => hint} -> text(hint, 100)
          _ -> nil
        end

      %{"name" => name, "description" => text(cmd["description"], 180), "hint" => hint}
    end
  end

  defp text(str, limit) when is_binary(str), do: String.slice(str, 0, limit)
  defp text(_, _), do: nil

  def capabilities(t),
    do: %{
      "efforts" => t.efforts,
      "models" => t.models,
      "effort" => t.config["reasoning_effort"],
      "steering" => t.steering,
      "controls" =>
        Map.new(t.controls, fn {id, options} ->
          {id, %{"value" => t.config[id], "options" => options}}
        end)
    }

  def config_update(t) do
    {t,
     [
       {:loopyard,
        %{
          "type" => "system",
          "subtype" => "init",
          "model" => t.config["model"],
          "capabilities" => capabilities(t)
        }}
     ]}
  end

  def configured(t, options) when is_list(options) do
    options =
      if Antigravity.on?(t), do: Antigravity.options(options), else: options

    config = Map.new(for %{"id" => id, "currentValue" => v} <- options, do: {id, v})

    models =
      case Enum.find(options, &(&1["id"] == "model")) do
        %{"options" => list} when is_list(list) ->
          for o <- list,
              do: %{
                "value" => o["value"],
                "displayName" => o["name"],
                # As Claude says its own: "Name · what it is for".
                "description" =>
                  Enum.join(Enum.reject([o["name"], o["description"]], &is_nil/1), " · ")
              }

        _ ->
          t.models
      end

    efforts =
      case Enum.find(options, &(&1["id"] == "reasoning_effort")) do
        %{"options" => choices} when is_list(choices) ->
          for %{"value" => v} <- choices, is_binary(v), do: v

        _ ->
          []
      end

    # A config snapshot can withdraw reasoning effort on a model switch.
    controls = selects(options)
    legacy = t.legacy_mode and not Map.has_key?(controls, "mode")
    controls = if legacy, do: Map.merge(Map.take(t.controls, ["mode"]), controls), else: controls
    drop = if legacy, do: @selects -- ["mode"], else: @selects
    current = Map.merge(Map.drop(t.config, drop), config)

    current =
      if current["reasoning_effort"] in efforts,
        do: current,
        else: Map.delete(current, "reasoning_effort")

    %{
      t
      | config: current,
        models: models,
        efforts: efforts,
        controls: controls,
        legacy_mode: legacy,
        revision: t.revision + 1
    }
  end

  def configured(t, _), do: t

  def initial_config(opts) do
    for {key, id} <- [model: "model", effort: "reasoning_effort", mode: "mode"],
        value = opts[key],
        is_binary(value) and value != "",
        do: %{"configId" => id, "value" => value}
  end

  def applied(t, "model", value, nil) do
    # With no refreshed options the old model cannot speak for the new one.
    config = t.config |> Map.put("model", value) |> Map.delete("reasoning_effort")

    %{
      t
      | config: config,
        efforts: [],
        controls: Map.drop(t.controls, ["fast-mode"]),
        revision: t.revision + 1
    }
  end

  def applied(t, id, value, options),
    do: configured(%{t | config: Map.put(t.config, id, value)}, options)
end
