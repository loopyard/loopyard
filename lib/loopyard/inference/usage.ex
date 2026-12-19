defmodule Loopyard.Inference.Usage do
  @moduledoc "Fold session totals, turn tokens, context and limits from the durable event stream."
  alias Loopyard.Inference.Pricing

  # Claude reports one running total for a session, at API prices. The total
  # carries on through a resume, onto another account too, and into the fork
  # a rewind starts (a new session id, the same total); it starts again from
  # nothing only when Loopyard starts Claude afresh. So what one turn cost is
  # the step up from the total before it. A resume can bring the total back
  # down, to where the transcript last recorded it (a rewind, or a process
  # that went before its total was written): the step is then from the
  # highest total seen at or under the new one, never the whole total.
  def spend(r, %{"type" => "system", "subtype" => "init"} = m, _at) do
    session = m["session_id"] || r.session

    %{
      r
      | session: session,
        last_uuid: if(session == r.session, do: r.last_uuid),
        usage_model: m["model"] || r.usage_model
    }
  end

  def spend(r, %{"type" => "result", "total_cost_usd" => total} = m, at) when is_number(total) do
    base = if total >= r.cost, do: r.cost, else: floor_total(r.totals, total)

    turn = %{
      at: at,
      account: r.account,
      usd: total - base,
      price: :reported,
      model: r.usage_model,
      tokens: tokens(m["usage"])
    }

    %{r | cost: total, totals: [total | r.totals], spent: [turn | r.spent], turn_tokens: %{}}
  end

  # Resolve the quote while replaying the model and provider of this turn.
  def spend(r, %{"type" => "result", "usage" => %{} = usage} = m, at) do
    model = m["model"] || r.usage_model
    quote = Pricing.estimate(Pricing.provider(r, m), model, usage)

    turn = %{
      at: at,
      account: r.account,
      model: model,
      usd: quote || 0,
      price: if(quote, do: :estimated, else: :unknown),
      tokens: tokens(usage)
    }

    %{r | spent: [turn | r.spent], turn_tokens: %{}}
  end

  def spend(r, %{"type" => "assistant", "message" => %{"id" => id, "usage" => %{} = usage}}, _at)
      when is_binary(id),
      do: %{r | turn_tokens: Map.put(r.turn_tokens, id, tokens(usage))}

  def spend(r, _m, _at), do: r

  defp floor_total(totals, total),
    do: totals |> Enum.filter(&(&1 <= total)) |> Enum.max(fn -> 0 end)

  # Everything the turn read and wrote, cached or not.
  @doc "Tokens the turn going now has used so far (0 between turns)."
  def live_tokens(%{turn_tokens: t}), do: t |> Map.values() |> Enum.sum()

  defp tokens(%{} = usage) do
    Enum.sum(
      for key <-
            ~w(input_tokens output_tokens cache_read_input_tokens cache_creation_input_tokens),
          n = usage[key],
          is_integer(n),
          do: n
    )
  end

  defp tokens(_), do: 0

  def usage(%{} = usage, nil) do
    context =
      Enum.sum(
        for key <- ~w(input_tokens cache_read_input_tokens cache_creation_input_tokens),
            n = usage[key],
            is_integer(n),
            do: n
      )

    if context > 0, do: [{:meter, %{context: context}}], else: []
  end

  def usage(_usage, _parent), do: []

  def meter(m) do
    window =
      case m["modelUsage"] do
        %{} = models ->
          models
          |> Map.values()
          |> Enum.map(& &1["contextWindow"])
          |> Enum.filter(&is_integer/1)
          |> Enum.max(fn -> nil end)

        _ ->
          nil
      end

    fields = Map.reject(%{window: window, cost: m["total_cost_usd"]}, fn {_k, v} -> is_nil(v) end)
    if fields == %{}, do: [], else: [{:meter, fields}]
  end

  # A limit of a model's own ("You've hit your Fable limit"), not the
  # account's (5-hour, weekly), with when it resets.
  def model_out(m, text) do
    resets = get_in(m, ["api_error_params", "rate_limit_info", "resetsAt"])

    with true <- is_binary(text) and is_integer(resets),
         [_, word] <- Regex.run(~r/hit your ([A-Za-z]+) limit/, text),
         false <- String.downcase(word) in ~w(weekly daily session usage plan) do
      {String.downcase(word), resets * 1_000}
    else
      _ -> nil
    end
  end

  def limit?(m),
    do: m["api_error_type"] == "rate_limit_error" or m["api_error"] == "usage_limit_reached"

  # Claude's words for a limit, without the way to buy more or the time zone:
  # "You've hit your Fable limit · resets Dec 12 at 6am." and what to do here.
  def limit_text(text, waits? \\ false)

  def limit_text(text, waits?) when is_binary(text) do
    said =
      text
      |> String.split(~r/\.\s+(Switch|Upgrade|Manage|Wait|Try)\b/, parts: 2)
      |> hd()
      |> String.replace(~r/\s*\([A-Za-z_]+\/[A-Za-z_\/]+\)/, "")
      |> String.trim_trailing(".")

    if waits?, do: said <> ".", else: said <> ". Pick another model or account to go on now."
  end

  def limit_text(_, _),
    do: "The account reached its limit. Pick another model or account to go on now."
end
