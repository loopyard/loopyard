defmodule Loopyard.Inference.IntegrationHealth do
  @moduledoc """
  Observe completed steps after attachment storage. Each provider selects
  checks. A check reports its own health or skips unrelated results. Only
  transitions are announced, and only for the process that produced them.
  """

  @callback observe(map()) :: :skip | :ok | {:error, String.t()}

  def observe(checks, down, item) do
    Enum.reduce(checks, {down, []}, fn check, {down, events} = acc ->
      case inspect_step(check, item) do
        :skip ->
          acc

        :ok ->
          if MapSet.member?(down, check),
            do: {MapSet.delete(down, check), [{check, :recovered} | events]},
            else: acc

        {:error, reason} ->
          if MapSet.member?(down, check),
            do: acc,
            else: {MapSet.put(down, check), [{check, {:error, reason}} | events]}
      end
    end)
  end

  # A faulty optional observer must not take down the agent it monitors.
  defp inspect_step(check, item) do
    case check.observe(item) do
      result when result in [:ok, :skip] -> result
      {:error, text} when is_binary(text) -> {:error, text}
    end
  rescue
    _ -> {:error, "Loopyard could not verify an integration for this agent."}
  end
end

defmodule Loopyard.Inference.IntegrationHealth.Tools do
  @moduledoc "Recognize failed Loopyard connections without treating a declined request as an outage."
  @behaviour Loopyard.Inference.IntegrationHealth

  @impl true
  def observe(%{kind: :tools_connection, connected: false}),
    do:
      {:error,
       "This agent lost its Loopyard tools. Approvals are unavailable. Check the tool connection in Agent settings."}

  def observe(%{kind: :tools_connection, connected: true}), do: :ok

  def observe(%{name: "mcp__loopyard__" <> _, status: :ok}), do: :ok

  # ACP can finish a refused permission or failed review with an empty
  # result. Keep that step failed, but trust the connected helper. Older
  # runners without a monitor still have the output-based warning below.
  def observe(%{name: "mcp__loopyard__" <> _, status: :error, output: "", tools_connected: true}),
    do: :skip

  def observe(%{name: "mcp__loopyard__" <> _, status: :error, output: text})
      when is_binary(text) do
    if text == "" or String.contains?(text, "Transport closed") do
      {:error,
       "A Loopyard tool failed to respond. Approvals may be unavailable. If this continues, check the tool connection in Agent settings."}
    else
      :skip
    end
  end

  def observe(_), do: :skip
end

defmodule Loopyard.Inference.IntegrationHealth.Images do
  @moduledoc "A promised preview must reach the transcript as a stored artifact."
  @behaviour Loopyard.Inference.IntegrationHealth

  @impl true
  def observe(%{status: :ok, images: [_ | _], integration: :image}), do: :ok

  def observe(%{integration: :image}),
    do:
      {:error,
       "An image did not reach chat. Ask the agent to check the file and attach it again."}

  def observe(_), do: :skip
end
