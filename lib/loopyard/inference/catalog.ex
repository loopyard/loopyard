defmodule Loopyard.Inference.Catalog do
  @moduledoc """
  A live catalog takes precedence over fallback choices. The same IDs and
  labels belong in New agent, running sessions, and the actions API.
  """
  alias Loopyard.Inference.Providers

  @callback fallback() :: [map()]
  @callback preferred?(map()) :: boolean()
  @callback name(binary()) :: binary() | nil
  # Whether what a process lists follows its version, the same for every
  # account; without it, one account's list says nothing of another's.
  @callback by_version?() :: boolean()
  @optional_callbacks by_version?: 0

  def available(provider, reported) do
    reported
    |> Enum.reject(&(&1.value in [nil, "", "default"]))
    |> Enum.uniq_by(& &1.value)
    |> case do
      [] -> Enum.map(provider.models, &Map.put(&1, :name, &1.title))
      choices -> choices
    end
  end

  def initial(provider, reported) do
    options =
      for model <- available(provider, reported) do
        %{value: model.value, title: title(model), line: line(model)}
      end

    # Some clients learn every model at launch. An empty form value
    # leaves that decision to the client for the first session.
    case options do
      [] ->
        default = %{value: "", title: "Account default", line: nil}
        {[default], default}

      [first | _] ->
        preferred = if policy = provider[:catalog], do: Enum.find(options, &policy.preferred?/1)
        {options, preferred || first}
    end
  end

  # Historical labels sometimes have only a wire ID. Each formatter
  # recognizes its own vocabulary and declines unknown names.
  def name(value) when value in [nil, ""], do: nil

  def name(value) do
    Enum.find_value(Providers.all(), value, fn provider ->
      if catalog = provider[:catalog], do: catalog.name(value)
    end)
  end

  def title(%{resolved: id}) when is_binary(id) and id != "", do: name(id)
  def title(%{title: title}) when is_binary(title) and title != "", do: title

  def title(model) do
    case split(model) do
      [title, _] when title != "" -> title
      _ -> if model[:name] in [nil, ""], do: name(model.value), else: model.name
    end
  end

  @doc "What a model is for, as its provider says it: the words after its name."
  def line(%{line: line}), do: line

  def line(model) do
    case split(model) do
      [_, line] -> line
      [text] when text != "" -> if text != title(model), do: text
      _ -> nil
    end
  end

  defp split(%{description: text}) when is_binary(text), do: String.split(text, " · ", parts: 2)
  defp split(_), do: []
end
