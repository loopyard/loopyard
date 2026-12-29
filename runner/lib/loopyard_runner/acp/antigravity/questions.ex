defmodule LoopyardRunner.Acp.Antigravity.Questions do
  @moduledoc "Each question has a field beside it for an answer in the person's own words."
  @behaviour LoopyardRunner.Acp.Form

  @impl true
  def notes(props) do
    for {key, _} <- props,
        is_map_key(props, key <> "_other"),
        into: %{},
        do: {key, key <> "_other"}
  end

  @impl true
  def secret?(_), do: false

  @impl true
  def other(%{many: true} = f, [_ | _] = picked, text), do: %{f.key => picked, f.note => text}
  def other(f, _, text), do: %{f.note => text}
end
