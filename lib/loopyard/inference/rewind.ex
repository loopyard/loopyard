defmodule Loopyard.Inference.Rewind do
  @moduledoc "Choose how the next launch recovers a conversation after a rewind."
  @callback restore(%Loopyard.Agent{}, map()) :: %Loopyard.Agent{}

  @callback before_message(map()) :: binary() | nil

  def before_message(reader) do
    policy = Loopyard.Inference.Providers.fetch(reader.provider)[:rewind] || __MODULE__.Rebuild
    policy.before_message(reader)
  end

  defmodule Rebuild do
    @behaviour Loopyard.Inference.Rewind
    def before_message(_), do: nil
    def restore(agent, _), do: %{agent | session_id: nil, resume_at: nil}
  end

  defmodule Fork do
    @behaviour Loopyard.Inference.Rewind
    def before_message(reader), do: reader.last_uuid

    def restore(%{session_id: id} = agent, %{session: id, at: at})
        when is_binary(id) and is_binary(at), do: %{agent | resume_at: at}

    def restore(agent, checkpoint),
      do: Loopyard.Inference.Rewind.Rebuild.restore(agent, checkpoint)
  end
end
