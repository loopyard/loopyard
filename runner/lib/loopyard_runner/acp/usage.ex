defmodule LoopyardRunner.Acp.Usage do
  @moduledoc "Normalize ACP limit windows and turn token counts."
  @doc "What an agent says of a plan's limits: nothing, unless it names its pool."
  def limits(_), do: []

  def limits(%{"pools" => pools}, pool) when is_list(pools) do
    windows =
      for %{"poolId" => ^pool, "meters" => meters} <- pools,
          %{"usedPercent" => used} = meter <- meters,
          is_number(used),
          into: %{} do
        {window_name(meter["window"]),
         %{
           "utilization" => used / 100,
           "resetsAt" => unix(meter["resetsAt"]),
           "status" => if(used >= 100, do: "rejected", else: "allowed")
         }}
      end

    case Enum.max_by(windows, fn {_, w} -> w["utilization"] end, fn -> nil end) do
      nil ->
        []

      {name, top} ->
        info = %{
          "status" => top["status"],
          "resetsAt" => top["resetsAt"],
          "rateLimitType" => name,
          "unifiedWindows" => windows
        }

        [{:loopyard, %{"type" => "rate_limit_event", "rate_limit_info" => info}}]
    end
  end

  def limits(_, _), do: []

  defp window_name("P7D"), do: "seven_day"
  defp window_name("PT5H"), do: "five_hour"
  defp window_name(other) when is_binary(other), do: String.downcase(other)
  defp window_name(_), do: "window"

  defp unix(iso) when is_binary(iso) do
    case DateTime.from_iso8601(iso) do
      {:ok, at, _} -> DateTime.to_unix(at)
      _ -> nil
    end
  end

  defp unix(_), do: nil

  def tokens(%{} = u) do
    %{
      "input_tokens" => u["inputTokens"] || 0,
      "output_tokens" => (u["outputTokens"] || 0) + (u["thoughtTokens"] || 0),
      "cache_read_input_tokens" => u["cachedReadTokens"] || 0,
      "cache_creation_input_tokens" => u["cachedWriteTokens"] || 0
    }
  end

  def tokens(_), do: nil

  @doc "Two parts of one turn, counted together."
  def add(nil, b), do: b
  def add(a, nil), do: a
  def add(a, b), do: Map.merge(a, b, fn _, x, y -> x + y end)
end
