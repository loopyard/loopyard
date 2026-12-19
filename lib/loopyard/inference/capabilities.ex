defmodule Loopyard.Inference.Capabilities do
  @moduledoc "Normalize advertised model choices and context from the shared event format."
  def models(%{"models" => models}) when is_list(models) do
    for %{"value" => value} = model <- models,
        is_binary(value),
        do: %{
          value: value,
          name: model["displayName"] || value,
          description: model["description"],
          resolved: model["resolvedModel"],
          features: model["features"],
          fast: model["supportsFastMode"] == true,
          efforts:
            if(model["supportsEffort"] == false,
              do: [],
              else: levels(model["supportedEffortLevels"])
            )
        }
  end

  def models(_), do: []

  def context(%{"totalTokens" => used, "maxTokens" => window})
      when is_integer(used) and is_integer(window),
      do: %{context: used, window: window}

  def context(_), do: %{}

  defp levels(nil), do: nil
  defp levels(values) when is_list(values), do: Enum.filter(values, &is_binary/1)
  defp levels(_), do: []
end
