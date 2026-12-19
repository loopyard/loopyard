defmodule Loopyard.Inference.Harness do
  @moduledoc """
  A harness registers its launcher and a set of independent integrations.
  Components own both their implementation and the controls they contribute.
  Reject conflicting owners at registration instead of silently overriding one.
  """
  @callback registration() :: map()

  def compose(base, components) do
    Enum.reduce(components, base, fn component, acc ->
      Map.merge(acc, component, fn
        :features, a, b -> a ++ b
        key, _, _ -> raise ArgumentError, "duplicate harness integration: #{key}"
      end)
    end)
    |> Map.put_new(:features, [])
    |> Map.put_new(:tasks, Loopyard.Inference.Tasks.None)
    |> Map.put_new(:approvals, Loopyard.Inference.Approvals.Manual)
    |> Map.put_new(:initial_efforts, [])
    |> Map.put_new(:rewind, Loopyard.Inference.Rewind.Rebuild)
    |> Map.put_new(:checks, [])
    |> Map.put_new(:pricing, :tokens)
    |> Map.put_new(:sign_in, nil)
  end

  def tasks(module), do: %{tasks: module, features: [:tasks | module.controls()]}
  def controls(module), do: %{controls: module, features: [:controls]}
  def commands(module), do: %{commands: module, features: [:commands]}
  def recovery(module), do: %{recovery: module}
  def plans(module), do: %{plans: module, features: [:plans]}
  def agent_messages, do: %{features: [:agent_messages]}
  def questions, do: %{features: [:questions]}
  def approvals(policy), do: %{approvals: policy}
  def usage(pricing), do: %{pricing: pricing, features: [:usage]}
  def effort(levels), do: %{initial_efforts: levels, features: [:effort]}
  def effort(levels, launch), do: Map.put(effort(levels), :launch_efforts, launch)
  def steering(module), do: %{steering: module, features: [:steer]}
end
