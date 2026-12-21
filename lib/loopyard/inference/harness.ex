defmodule Loopyard.Inference.Harness do
  @moduledoc """
  A harness registers its launcher and a set of independent integrations.
  Components own both their implementation and the controls they contribute.
  Reject conflicting owners at registration instead of silently overriding one.
  """
  @callback registration() :: map()

  @doc """
  Validate provider identities before generating lookup clauses. A mismatched
  account kind can otherwise hand credentials to the wrong adapter. Older
  transcripts identify the harness by name alone.
  """
  def registry!(registrations) do
    registrations =
      for provider <- registrations do
        for key <- [:kind, :name, :maker, :cli] do
          unless is_binary(provider[key]) and String.trim(provider[key]) != "" do
            raise ArgumentError, "missing harness #{key}"
          end
        end

        for key <- [:launch, :credentials, :wire] do
          unless is_atom(provider[key]) and not is_nil(provider[key]) do
            raise ArgumentError, "missing #{key} adapter for #{provider.kind}"
          end
        end

        expected = if provider.kind == "claude", do: nil, else: provider.kind

        if Map.get(provider, :account, expected) != expected do
          raise ArgumentError, "account kind does not match #{provider.kind}"
        end

        unique!(provider.models, & &1.value, "model in #{provider.kind}")
        Map.put(provider, :account, expected)
      end

    unique!(registrations, & &1.kind, "provider kind")
    unique!(registrations, & &1.name, "harness name")
    unique!(Enum.filter(registrations, & &1.sign_in), & &1.sign_in.path, "sign-in path")
    registrations
  end

  defp unique!(values, key, label) do
    Enum.reduce(values, MapSet.new(), fn value, seen ->
      id = key.(value)
      if id in seen, do: raise(ArgumentError, "duplicate #{label}: #{id}")
      MapSet.put(seen, id)
    end)
  end

  def compose(base, components) do
    Enum.reduce(components, base, fn component, acc ->
      Map.merge(acc, component, fn
        :features, a, b -> a ++ b
        key, _, _ -> raise ArgumentError, "duplicate harness integration: #{key}"
      end)
    end)
    |> Map.put_new(:features, [])
    |> Map.put_new(:models, [])
    |> tap(&unique!(&1.features, fn id -> id end, "feature"))
    |> Map.put_new(:tasks, Loopyard.Inference.Tasks.None)
    |> Map.put_new(:approvals, Loopyard.Inference.Approvals.Manual)
    |> Map.put_new(:initial_efforts, [])
    |> Map.put_new(:rewind, Loopyard.Inference.Rewind.Rebuild)
    |> Map.put_new(:checks, [])
    |> Map.put_new(:pricing, :tokens)
    |> Map.put_new(:sign_in, nil)
    # A headless or experimental harness installs nothing on a machine.
    |> Map.put_new(:install, nil)
  end

  def catalog(module), do: %{catalog: module, models: module.fallback()}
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
