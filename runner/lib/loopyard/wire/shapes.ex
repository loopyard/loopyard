defmodule Loopyard.Wire.Shapes do
  @moduledoc """
  `Loopyard.Wire` over Tether: the protocol both ends name, and the shape
  of every field, for the handlers on each side (`Loopyard.RunnerLink` takes
  what a runner sends, `LoopyardRunner.Link.Handler` what a mothership
  sends).

  The runner dials, so it is the client; the mothership is the server. A
  message is the `Loopyard.Wire` term itself, so what acts on one doesn't
  know which link it came over.

  Tether checks only that a message is plain data within a frame. Every
  other check is here: each handler has one clause per message, with these
  guards for each field's type, size and range, and the few checks no guard
  can make (valid UTF-8, the items of a list or map, free-form plain data)
  in its body. A message no clause matches is not understood, and dropped.

  Every field is bounded. A file goes in one message, up to 40 MB, as over
  the WebSocket; the links it runs on (a Unix socket on one machine, TLS
  across a network: `Loopyard.RunnerLink`) carry that in moments to seconds,
  and Tether sends a big message in parts so small ones are not held up.

  Changing what a message means, or its shape, moves `versions/0` on both
  sides: Tether compares the numbers, not the shapes, and a runner that
  shares no number with the server is refused before it is let in.
  """

  @doc "The name both ends give Tether as `protocol:`."
  def protocol, do: "loopyard.wire"

  @doc "The versions of this protocol both ends speak (`versions:`)."
  def versions, do: [1]

  @doc """
  The largest frame either end reads: the largest line (`line/1`, 96 MB)
  and its envelope.
  """
  def max_frame_bytes, do: 100_663_296

  @doc """
  The most streams open on one runner's link at once (`max_streams:`, on
  both ends): a forwarded port's connections, every port of every agent on
  that machine together. A browser opens about six connections to a dev
  server at a time (the doors speak no HTTP/2) and the door closes each
  after one answer, a page's WebSocket stays open, and a machine serves a
  few agents' ports to a few people: 64 is ten pages loading at the same
  moment, where Tether's default of 32 would turn a busy page away. Past it the visitor is told the
  machine is busy (`Loopyard.Ports`).
  """
  def max_streams, do: 64

  @doc """
  How much of a stream either end holds unread to begin with
  (`stream_window_bytes:`), unless the stream says its own: Tether's 1 MB.
  A sender moves about a window per round trip, so on a link of 5 ms or
  more Tether doubles one that is read as fast as it comes, up to 16 MB: a
  download from a machine's dev server far away gets a wide one by itself,
  and a terminal or a screen nobody reads fast keeps the megabyte.
  """
  def stream_window_bytes, do: 1_048_576

  @doc """
  The window of a move's stream (`window:`, said by the server where it
  opens one and by the machine where it accepts it): the widest Tether
  gives one stream. A move is as fast as the smaller window on its two
  links, and a megabyte was 5 MB/s at 160 ms where this is 30 (Tether's
  `bench/long_link.exs`, December 2026). Said, and not left to grow, so a
  move between two machines in one room has it too: no window grows on a
  link under 5 ms. The two moves a machine may have at once hold at most
  32 MB at each end, and only while a reader is slower than its writer.
  """
  def move_window_bytes, do: 16_777_216

  @doc """
  The windows of all of a link's streams together (`max_streams_bytes:`):
  a megabyte for each of the 64, and as much again for the wide ones, two
  moves' and those that grew. With none left a window grows no more and a
  move is told the machine is busy, and waits.
  """
  def max_streams_bytes, do: 134_217_728

  @doc "The largest line in or out of a process: what a WebSocket frame takes."
  def max_line, do: 96_000_000

  # What a field without its own range is: a signed 64-bit integer.
  defguard int(v)
           when is_integer(v) and v >= -9_223_372_036_854_775_808 and
                  v <= 9_223_372_036_854_775_807

  defguard int(v, min) when int(v) and v >= min

  defguard bytes(v, max) when is_binary(v) and byte_size(v) <= max

  # A string is also valid UTF-8, checked with `utf8?/1` in the body.
  defguard proc(v) when bytes(v, 256)
  defguard ref(v) when bytes(v, 256)
  defguard text(v) when bytes(v, 65_536)
  defguard path(v) when bytes(v, 4_096)
  defguard machine(v) when bytes(v, 256)

  # Lines in and out are a process's own: a line of stream-json can hold a
  # picture, and a message in can carry attached files inline, so they are
  # allowed what a WebSocket frame is (96 MB), as over the WebSocket.
  # Bytes, not text.
  defguard line(v) when bytes(v, 96_000_000)

  defguard port(v) when is_integer(v) and v >= 0 and v <= 65_535

  # A list of at most `max` items; an improper list is no list.
  defguard list(v, max) when is_list(v) and length(v) <= max

  @doc "Whether every one of `strings` is valid UTF-8."
  def utf8?(strings), do: Enum.all?(strings, &String.valid?/1)

  @doc "Whether every item of `list` is a string of at most `max` bytes."
  def strings?(list, max),
    do: Enum.all?(list, &(is_binary(&1) and byte_size(&1) <= max and String.valid?(&1)))

  @doc "A process's environment: string names of 1 KB to string values of 1 MB."
  def env?(env) when is_map(env) and map_size(env) <= 10_000,
    do: Enum.all?(env, fn {k, v} -> strings?([k], 1_024) and strings?([v], 1_048_576) end)

  def env?(_env), do: false

  @doc "`hello`'s processes: `{proc, seq, os_pid}` each."
  def proc_rows?(rows),
    do:
      Enum.all?(rows, fn
        {proc, seq, os_pid} when proc(proc) and int(seq) and int(os_pid) -> utf8?([proc])
        _ -> false
      end)

  @doc "`ports`' rows: `{proc, port, info}` each, `info` plain data."
  def port_rows?(rows),
    do:
      Enum.all?(rows, fn
        {proc, port, info} when proc(proc) and port(port) -> utf8?([proc]) and plain?(info)
        _ -> false
      end)

  @doc """
  The hello a runner dials with: its machine, and optionally its run (one
  start of a runner) and `rejoin` (after it was replaced). Nothing else.
  """
  def hello?(%{machine: machine} = hello) when machine(machine) and not is_struct(hello) do
    Enum.all?(hello, fn
      {:machine, machine} -> String.valid?(machine)
      {:run, nil} -> true
      {:run, run} when bytes(run, 64) -> String.valid?(run)
      {:rejoin, rejoin} when is_boolean(rejoin) or is_nil(rejoin) -> true
      _ -> false
    end)
  end

  def hello?(_hello), do: false

  @doc """
  Free-form data (facts, vitals, a port's info, a proposal): what JSON
  holds. Strings (valid UTF-8), 64-bit integers, floats, booleans, nil,
  lists and maps with string keys; at most 10,000 items, 16 deep.
  """
  def plain?(v), do: json(v, 10_000, 16) != false

  # What is left of the items it may hold, or false at the first thing it
  # may not.
  defp json(_v, left, _depth) when left <= 0, do: false
  defp json(_v, _left, depth) when depth < 0, do: false

  defp json(v, left, _depth) when is_binary(v),
    do: if(String.valid?(v), do: left - 1, else: false)

  defp json(v, left, _depth) when int(v), do: left - 1
  defp json(v, _left, _depth) when is_integer(v), do: false
  defp json(v, left, _depth) when is_float(v) or is_boolean(v) or is_nil(v), do: left - 1
  defp json([], left, _depth), do: left - 1

  defp json([v | rest], left, depth) do
    with left when left != false <- json(v, left, depth - 1),
         do: if(is_list(rest), do: json(rest, left, depth), else: false)
  end

  defp json(v, left, depth) when is_map(v) and not is_struct(v) do
    Enum.reduce_while(v, left - 1, fn
      {k, x}, left when is_binary(k) ->
        with left when left != false <- json(k, left, depth - 1),
             left when left != false <- json(x, left, depth - 1) do
          {:cont, left}
        else
          _ -> {:halt, false}
        end

      _, _ ->
        {:halt, false}
    end)
  end

  defp json(_v, _left, _depth), do: false
end
