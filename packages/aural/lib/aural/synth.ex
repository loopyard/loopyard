defmodule Aural.Synth do
  @moduledoc """
  The sound: a slow pad, in the manner of Loscil. Six voices of a D minor
  ninth, each swelling in and out on its own cycle of half a minute to a
  minute, so the chord is never the same twice and nothing ever starts or
  stops.

  A voice is two sines a fraction of a hertz apart, which drift against each
  other, and a little of the octave above for warmth. The cycles are of
  lengths that share no factor, so the voices do not line up again for days.
  Over them is a breath of air: filtered noise, very quiet, on a cycle of
  its own. Nothing holds still in the low end. A first try held C2, G2 and
  brown noise steady, and that is the sound of a motor.

  `level` (0.0 to 1.0) is how much is going on. The low voices are always
  there; the upper ones and the air are mostly held back until there is
  work, so a busy fleet is a fuller, brighter chord, not a louder one. It
  moves slowly: a tenth of the way to where it is headed in each chunk,
  along a straight line inside the chunk, so nothing steps.

  Pure: a state in, a state and 16-bit little-endian mono samples out.
  """

  @rate 24_000
  @tau 2 * :math.pi()

  # {hertz, drift in hertz, cycle in seconds, where in its cycle it starts,
  #  loudness, how much of it there is with nothing going on}
  @voices [
    {73.42, 0.07, 71.0, 0.30, 0.05, 1.0},
    {146.83, 0.11, 53.0, 0.55, 0.10, 1.0},
    {220.00, 0.13, 37.0, 0.10, 0.09, 1.0},
    {261.63, 0.17, 43.0, 0.80, 0.07, 0.6},
    {329.63, 0.19, 29.0, 0.40, 0.06, 0.3},
    {440.00, 0.23, 61.0, 0.95, 0.04, 0.2}
  ]

  @doc "Samples a second."
  def rate, do: @rate

  @doc "A synth at its start."
  def new, do: %{n: 0, air: 0.0, level: 0.0}

  @doc "The next `count` samples, heading for `target`. Returns `{pcm, state}`."
  def chunk(%{n: n, air: air, level: from} = state, count, target) do
    to = from + (min(max(target, 0.0), 1.0) - from) * 0.1
    step = (to - from) / count

    {samples, air} =
      Enum.map_reduce(0..(count - 1), air, fn i, air ->
        # White noise through one pole: what is left is a soft hiss.
        air = air + 0.3 * (:rand.uniform() * 2 - 1 - air)
        {sample((n + i) / @rate, air, from + step * i), air}
      end)

    {IO.iodata_to_binary(samples), %{state | n: n + count, air: air, level: to}}
  end

  defp sample(t, air, level) do
    pad =
      Enum.reduce(@voices, 0.0, fn {hz, drift, cycle, start, loud, idle}, sum ->
        tone = (sine(hz - drift, t) + sine(hz + drift, t)) * 0.5 + sine(hz * 2, t) * 0.2
        sum + tone * swell(t, cycle, start) * loud * (idle + (1 - idle) * level)
      end)

    value = pad + air * 0.04 * swell(t, 47.0, 0.6) * (0.4 + 0.6 * level)
    <<round(min(max(value, -1.0), 1.0) * 32_767)::signed-little-16>>
  end

  # From nothing to full and back, once a cycle, easing at both ends.
  defp swell(t, cycle, start) do
    half = 0.5 - 0.5 * :math.cos(@tau * (t / cycle + start))
    half * half
  end

  defp sine(hz, t), do: :math.sin(@tau * hz * t)
end
