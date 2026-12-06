defmodule Aural.Synth do
  @moduledoc """
  The sound: brown noise over a quiet drone on C, breathing slowly.

  Brown noise (white noise through a leaky sum, so it falls 6 dB an octave)
  is the bed: it masks a room without a tune to follow. Under it sit C2 and
  G2, with a little C3 so a small speaker that cannot reach the low two
  still has a note. Everything swells and eases by 15% every ten seconds.

  `level` (0.0 to 1.0) is how much is going on. It lifts the noise a little
  and brings in a G3. It moves slowly: a tenth of the way to where it is
  headed in each chunk, along a straight line inside the chunk, so nothing
  steps.

  Pure: a state in, a state and 16-bit little-endian mono samples out.
  """

  @rate 24_000
  @tau 2 * :math.pi()

  @doc "Samples a second."
  def rate, do: @rate

  @doc "A synth at its start."
  def new, do: %{n: 0, brown: 0.0, level: 0.0}

  @doc "The next `count` samples, heading for `target`. Returns `{pcm, state}`."
  def chunk(%{n: n, brown: brown, level: from} = state, count, target) do
    to = from + (min(max(target, 0.0), 1.0) - from) * 0.1
    step = (to - from) / count

    {samples, brown} =
      Enum.map_reduce(0..(count - 1), brown, fn i, brown ->
        brown = brown * 0.995 + (:rand.uniform() * 2 - 1) * 0.07
        {sample((n + i) / @rate, brown, from + step * i), brown}
      end)

    {IO.iodata_to_binary(samples), %{state | n: n + count, brown: brown, level: to}}
  end

  defp sample(t, brown, level) do
    drone =
      sine(65.41, t) * 0.10 + sine(98.0, t) * 0.06 + sine(130.81, t) * 0.03 +
        sine(196.0, t) * 0.03 * level

    breath = 0.925 + 0.075 * sine(0.1, t)
    value = (brown * 0.3 * (0.8 + 0.3 * level) + drone) * breath
    <<round(min(max(value, -1.0), 1.0) * 32_767)::signed-little-16>>
  end

  defp sine(hz, t), do: :math.sin(@tau * hz * t)
end
