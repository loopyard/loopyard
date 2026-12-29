defmodule Loopyard.Moves.Rate do
  @moduledoc """
  How fast a figure on a page goes up: the average over the last ten
  seconds of the very figure that is shown, so that who counts along comes
  to the same. Of what has arrived, not of what was sent: that is deflated,
  and how much smaller it gets differs from file to file.
  """

  @window 10_000
  # Before this nothing is said: a first piece is no rate.
  @least 1_000

  @type t :: [{at :: integer(), figure :: non_neg_integer()}]

  @doc """
  The figure is `n` at `now` (ms). One that went down is counted from
  there: what lay there already was looked through again.
  """
  @spec at(t(), integer(), non_neg_integer()) :: t()
  def at([{_, was} | _], now, n) when n < was, do: [{now, n}]

  def at(samples, now, n) do
    {lately, before} = Enum.split_while(samples, fn {at, _} -> at > now - @window end)
    # And the last before those: from there to now is the whole window.
    [{now, n} | lately ++ Enum.take(before, 1)]
  end

  @doc "How much a second, up to the last figure; 0 while that is not known."
  @spec per_second(t()) :: non_neg_integer()
  def per_second([{now, n} | _] = samples) do
    {then, was} = List.last(samples)
    if now - then >= @least, do: div((n - was) * 1000, now - then), else: 0
  end

  def per_second([]), do: 0
end
