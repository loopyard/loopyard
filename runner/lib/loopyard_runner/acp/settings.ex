defmodule LoopyardRunner.Acp.Settings do
  @moduledoc "Translate model and effort choices, including withdrawal of obsolete settings."
  def capabilities(t),
    do: %{
      "efforts" => t.efforts,
      "models" => t.models,
      "effort" => t.config["reasoning_effort"],
      "steering" => t.steering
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
    current = Map.merge(t.config, config)

    current =
      if current["reasoning_effort"] in efforts,
        do: current,
        else: Map.delete(current, "reasoning_effort")

    %{t | config: current, models: models, efforts: efforts}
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
    %{t | config: config, efforts: []}
  end

  def applied(t, id, value, options),
    do: configured(%{t | config: Map.put(t.config, id, value)}, options)
end
