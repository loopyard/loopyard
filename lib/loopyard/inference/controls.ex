defmodule Loopyard.Inference.Controls do
  @moduledoc """
  Live controls belong to the process that advertised them. A provider
  supplies the choices, a native request and any session notifications.
  Model and effort are stored preferences. These controls are never
  replayed as preferences on a different process.
  """
  @callback observe(map(), map()) :: map()
  @callback choices(map(), map() | nil) :: [map()]
  @type request :: {binary(), map()}
  @callback request(binary(), binary()) :: request() | {:read_back, request()}

  def observe(nil, caps, _), do: caps
  def observe(module, caps, event), do: module.observe(caps, event)

  def prepare(session, key, value) do
    if choice(session, key, value) do
      module = Loopyard.Inference.Providers.fetch(session.provider).controls

      case module.request(key, value) do
        {:read_back, request} -> {request, {:control, key, :read_back}}
        request -> {request, {:control, key, :ack}}
      end
    end
  end

  def pending(state) do
    Enum.find_value(state[:requests] || %{}, fn
      {_, {:control, key, _}} -> key
      {_, {:model, _, _}} -> "model"
      {_, {:effort, _, _}} -> "effort"
      _ -> nil
    end)
  end

  def choice(session, key, value) when is_binary(key) and is_binary(value) do
    with %{choices: choices, value: current} when current != value <-
           Enum.find(session.controls, &(&1.key == key)) do
      Enum.find(choices, &(&1.value == value))
    else
      _ -> nil
    end
  end

  def choice(_, _, _), do: nil

  def option(value, name, hint, confirm \\ nil),
    do: %{value: value, name: name, hint: hint, confirm: confirm}

  def field(key, label, value, choices) do
    with [_a, _b | _] <- choices, %{name: name} <- Enum.find(choices, &(&1.value == value)) do
      %{key: key, label: label, value: value, name: name, choices: choices}
    else
      _ -> nil
    end
  end
end
