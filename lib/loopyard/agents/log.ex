defmodule Loopyard.Agents.Log do
  @moduledoc """
  An agent's record: one JSON object per line in `agents/<id>/log.jsonl`,
  appended as things happen and never rewritten. The conversation on screen is
  built by reading it, so a better reading applies to old conversations too.

  Kinds of entry (`"k"`):

    * `"out"` — a line Claude printed, as decoded JSON in `"m"`, with the
      process incarnation `"i"` and the runner's line number `"s"`. Images are
      moved out to files first (`Loopyard.Artifacts`).
    * `"raw"` — a line that was not JSON, as text in `"line"`.
    * `"in"` — a line Loopyard wrote to Claude, in `"m"`. `"d": false` means it
      is waiting for a process; a later `"sent"` entry with `"of"` listing the
      numbers of what was waiting says they were handed over as one message. `"ly"` marks a message Loopyard wrote
      itself (around an account move) rather than the person.
    * `"note"` — something Loopyard did or saw: `"e"` is `starting`, `installing`
      (its machine installs the coding agent first: `"cli"`), `started`,
      `start_failed` (`"wait": true` while a pinned version is fetched
      first), `exited` (`"why": "handled"` when the line after it says what
      happened), `gone`, `moved`, `rolled_back`, `harness` (its CLI on the
      machine: not fetched, not installed, slow to start) or `error`.

  Every entry has a number `"n"` and a time `"t"`. Tokens and environments are
  never written here.
  """

  def file(agent_id), do: Loopyard.path(["agents", agent_id, "log.jsonl"])

  @doc """
  Every entry, oldest first. A line that cannot be read is skipped.

  Read a line at a time, and every string decoded copied out of its line:
  a string left pointing into the record kept the whole record's bytes
  alive for as long as one message from it was held.
  """
  def read(agent_id) do
    path = file(agent_id)

    if File.exists?(path) do
      for line <- File.stream!(path, :line),
          {:ok, %{} = entry} <- [Jason.decode(line, strings: :copy)],
          do: entry
    else
      []
    end
  end

  @doc "Open the record for appending."
  def open(agent_id) do
    File.mkdir_p!(Path.dirname(file(agent_id)))
    File.open!(file(agent_id), [:append, :binary])
  end

  @doc """
  Whether an entry is the agent doing something: the person's message, or
  Claude working (what it says, its tools and what they gave back, a turn's
  end). Loopyard's own notes (starting, stopped, gone) and Claude's start-up
  lines are not, so an agent waking or going to rest keeps its place in a
  list ordered by when each last did something.
  """
  def activity?(%{"k" => "in"} = entry), do: entry["ly"] in [nil, false]
  def activity?(%{"k" => "out", "m" => %{"type" => type}}), do: type in ~w(assistant user result)
  def activity?(_entry), do: false

  @doc "When the last of `entries` that is activity happened, or nil."
  def last_activity(entries) do
    Enum.find_value(Enum.reverse(entries), fn entry ->
      activity?(entry) && is_integer(entry["t"]) && entry["t"]
    end)
  end

  @doc """
  The same from the record on disk, read from its end only: for an agent
  saved before it kept this time itself. Nil when the end of the record
  holds none.
  """
  def last_activity_on_disk(agent_id, bytes \\ 262_144) do
    with {:ok, io} <- File.open(file(agent_id), [:read, :binary]),
         {:ok, size} <- :file.position(io, :eof),
         from = max(size - bytes, 0),
         {:ok, data} <- :file.pread(io, from, size - from) do
      File.close(io)

      data
      |> String.split("\n", trim: true)
      |> Enum.flat_map(fn line ->
        case Jason.decode(line) do
          {:ok, %{} = entry} -> [entry]
          _ -> []
        end
      end)
      |> last_activity()
    else
      _ -> nil
    end
  end

  @doc "Append one entry."
  def append(device, %{} = entry), do: IO.binwrite(device, [encode(entry), ?\n])

  # The record is JSON and a program can print anything. An entry holding
  # bytes that are not text is written with each such byte replaced, never
  # refused: a refusal took the agent's server down, every time the line was
  # sent again (2026-12-20).
  defp encode(entry) do
    Jason.encode_to_iodata!(entry)
  rescue
    Jason.EncodeError -> entry |> scrub() |> Jason.encode_to_iodata!()
  end

  defp scrub(text) when is_binary(text), do: String.replace_invalid(text)
  defp scrub(%{} = map), do: Map.new(map, fn {k, v} -> {scrub(k), scrub(v)} end)
  defp scrub(list) when is_list(list), do: Enum.map(list, &scrub/1)
  defp scrub(other), do: other
end
