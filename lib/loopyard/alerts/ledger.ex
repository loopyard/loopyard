defmodule Loopyard.Alerts.Ledger do
  @moduledoc """
  What is open and what was told, so that a problem is told once and taken
  back when it is over. Plain data and no clock of its own: `step/5` is
  given how things stand and returns the ledger after it, with what to send
  and what to withdraw.

      %{open: %{key => %{id:, kind:, agents:, since:, told: nil | ms, to: [person id]}},
        rest: %{"kind:cause" => ms}}

  `id` is what the copy on a phone goes by. `rest` is when each cause was
  last told.
  """

  def new, do: %{open: %{}, rest: %{}}

  @doc """
  One look. `alerts` is `[{rule, alert}]` as they are now; `decide` is
  `(alert, rule, since) -> {:tell, people} | :later | :nobody`; `over?`
  says of an open entry no longer given whether it is over, or only not
  known: a server that just started has not heard from its agents, which is
  not that they were answered.

  Returns `{ledger, [{:send, id, alert, people} | {:withdraw, id, people}]}`.
  """
  def step(ledger, alerts, now, decide, over?) do
    given = Map.new(alerts, fn {_rule, alert} -> {alert.key, alert} end)

    {over, open} =
      Enum.split_with(ledger.open, fn {key, entry} ->
        not is_map_key(given, key) and over?.(entry)
      end)

    withdraw = for {_key, %{told: at} = e} <- over, at != nil, do: {:withdraw, e.id, e.to}
    ledger = %{ledger | open: Map.new(open)}

    {ledger, sent} =
      Enum.reduce(alerts, {ledger, []}, fn {rule, alert}, {ledger, out} ->
        entry =
          Map.merge(
            ledger.open[alert.key] ||
              %{id: Loopyard.new_id(), since: now, told: nil, to: []},
            %{kind: alert.kind, agents: alert.agents}
          )

        with nil <- entry.told,
             false <- resting?(ledger, rule, alert, now),
             {:tell, [_ | _] = people} <- decide.(alert, rule, entry.since) do
          entry = %{entry | told: now, to: people}
          ledger = ledger |> keep(alert.key, entry) |> rest(alert, now)
          {ledger, [{:send, entry.id, alert, people} | out]}
        else
          _ -> {keep(ledger, alert.key, entry), out}
        end
      end)

    {%{ledger | rest: fresh(ledger.rest, now)}, withdraw ++ Enum.reverse(sent)}
  end

  @doc "What was not taken after all is told again at a later look."
  def untold(ledger, id) do
    open =
      Map.new(ledger.open, fn
        {key, %{id: ^id} = entry} -> {key, %{entry | told: nil, to: []}}
        other -> other
      end)

    %{ledger | open: open}
  end

  defp keep(ledger, key, entry), do: put_in(ledger.open[key], entry)

  defp resting?(ledger, rule, alert, now) do
    case alert.cause && ledger.rest["#{alert.kind}:#{alert.cause}"] do
      at when is_integer(at) -> now - at < rule.rest_ms()
      _ -> false
    end
  end

  defp rest(ledger, %{cause: nil}, _now), do: ledger
  defp rest(ledger, alert, now), do: put_in(ledger.rest["#{alert.kind}:#{alert.cause}"], now)

  # Nothing rests longer than a day.
  defp fresh(rest, now), do: Map.reject(rest, fn {_, at} -> now - at > 86_400_000 end)

  # --- on disk ---

  def dump(ledger), do: %{"open" => ledger.open, "rest" => ledger.rest}

  def load(%{"open" => %{} = open, "rest" => %{} = rest}) do
    open =
      for {key, %{"id" => id, "since" => since, "kind" => kind} = e} <- open, into: %{} do
        {key,
         %{
           id: id,
           kind: kind,
           since: since,
           told: e["told"],
           to: e["to"] || [],
           agents: e["agents"] || []
         }}
      end

    %{open: open, rest: rest}
  end

  def load(_other), do: new()
end
