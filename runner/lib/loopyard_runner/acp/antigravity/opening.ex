defmodule LoopyardRunner.Acp.Antigravity.Opening do
  @moduledoc """
  The brief goes in `_meta.antigravity.systemPrompt.append`. Settings given
  with `session/new` are ignored, without a word: they are made once the
  session is open.
  """
  @behaviour LoopyardRunner.Acp.Opening

  @impl true
  def params(opts) do
    case opts[:brief] do
      brief when is_binary(brief) and brief != "" ->
        %{"_meta" => %{"antigravity" => %{"systemPrompt" => %{"append" => brief}}}}

      _ ->
        %{}
    end
  end

  @impl true
  def after_open(opts), do: LoopyardRunner.Acp.Settings.initial_config(opts)
end
