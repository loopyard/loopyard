defmodule Loopyard.Inference.Steering do
  @moduledoc """
  Delivery receipts for a harness that accepts input during a running turn.
  A runner writing stdin is distinct from the harness accepting the input.
  Keep the original user row through both steps, including during replay.
  """

  def track(reader, n, %{"steer_id" => n} = message) when is_integer(n) do
    put_in(reader.steers[n], Map.delete(message, "steer_id"))
  end

  def track(reader, _, _), do: reader

  def settle(reader, n, status) do
    case Map.pop(reader.steers, n) do
      {nil, _} -> {reader, []}
      {message, rest} -> finish(%{reader | steers: rest}, n, status, message)
    end
  end

  defp finish(reader, n, "deferred", message) do
    # Keep later messages behind this one until the turn ends.
    reader = %{
      reader
      | pending: Map.put(reader.pending, n, message),
        steer_deferred: reader.turn_open
    }

    {reader, [{:patch, "u:#{n}", %{sending: false, waiting: true}}, :flush_if_ready]}
  end

  defp finish(reader, n, status, _) do
    id = "u:#{n}"
    ops = [{:patch, id, %{waiting: false, sending: false}}, {:move, id}]

    if status == "accepted" do
      {reader, ops ++ [:flush_if_ready]}
    else
      note = %{
        id: "steer:#{n}",
        kind: :note,
        tone: :error,
        at: reader.at,
        text: "Delivery of this follow-up is uncertain. Check before sending it again.",
        detail: nil
      }

      {reader, ops ++ [{:put, note}, :flush_if_ready]}
    end
  end

  # Only retry a line that never reached the process. A lost acknowledgement
  # must not cause a command to run twice after a crash.
  def close(reader) do
    unwritten = for {_, {_, %{"steer_id" => n}}} <- reader.flying, into: MapSet.new(), do: n

    Enum.reduce(Enum.sort(Map.keys(reader.steers)), {reader, []}, fn n, {r, ops} ->
      {r, more} = settle(r, n, if(n in unwritten, do: "deferred", else: "unknown"))
      {r, ops ++ List.delete(more, :flush_if_ready)}
    end)
  end
end
