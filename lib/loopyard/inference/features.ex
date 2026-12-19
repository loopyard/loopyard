defmodule Loopyard.Inference.Features do
  @moduledoc "Intersect installed components with the live handshake and selected model."
  def resolve(adapter, negotiated, selected, draining) do
    # A handshake or model can narrow the registered set, never expand it.
    features = if draining, do: [], else: adapter.features

    features =
      if :steer in features and
           (is_nil(adapter[:steering]) or not adapter.steering.available?(negotiated)),
         do: List.delete(features, :steer),
         else: features

    features = features |> restrict(negotiated["features"]) |> restrict(selected[:features])
    features = if :tasks in features, do: features, else: features -- [:cancel_task, :background]

    efforts =
      cond do
        :effort not in features ->
          []

        is_list(negotiated["efforts"]) and is_list(selected[:efforts]) ->
          Enum.filter(negotiated["efforts"], &(&1 in selected.efforts))

        is_list(negotiated["efforts"]) ->
          negotiated["efforts"]

        selected && selected[:efforts] != nil ->
          selected.efforts

        true ->
          Map.get(adapter, :initial_efforts, [])
      end

    efforts = Enum.filter(efforts, &is_binary/1)
    features = if efforts == [], do: List.delete(features, :effort), else: features

    %{
      name: adapter[:name] || "Agent",
      features: features,
      efforts: efforts,
      draining: draining
    }
  end

  defp restrict(features, nil), do: features

  defp restrict(features, allowed) when is_list(allowed),
    do: Enum.filter(features, &(&1 in allowed or Atom.to_string(&1) in allowed))

  defp restrict(_, _), do: []
end
