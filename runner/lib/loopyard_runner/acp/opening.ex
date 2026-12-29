defmodule LoopyardRunner.Acp.Opening do
  @moduledoc "What a session is opened with."
  alias LoopyardRunner.Acp.{Prompt, Settings}

  @doc "The fields beside the folder and the tools."
  @callback params(opts :: map()) :: map()
  @doc "Settings to make one after another once it is open, before it is said to be there."
  @callback after_open(opts :: map()) :: [map()]

  def params(opts) do
    %{
      "systemPrompt" => Prompt.system_prompt(opts[:brief]),
      "configOptions" => Settings.initial_config(opts)
    }
    |> Map.reject(fn {_, v} -> v in [nil, []] end)
  end

  def after_open(_opts), do: []
end
