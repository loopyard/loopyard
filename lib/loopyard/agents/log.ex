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
    * `"note"` — something Loopyard did or saw: `"e"` is `starting`, `started`,
      `start_failed`, `exited`, `gone`, `moved` or `error`.

  Every entry has a number `"n"` and a time `"t"`. Tokens and environments are
  never written here.
  """

  def file(agent_id), do: Loopyard.path(["agents", agent_id, "log.jsonl"])

  @doc "Every entry, oldest first. A line that cannot be read is skipped."
  def read(agent_id) do
    case File.read(file(agent_id)) do
      {:ok, data} ->
        for line <- String.split(data, "\n", trim: true),
            {:ok, %{} = entry} <- [Jason.decode(line)],
            do: entry

      _ ->
        []
    end
  end

  @doc "Open the record for appending."
  def open(agent_id) do
    File.mkdir_p!(Path.dirname(file(agent_id)))
    File.open!(file(agent_id), [:append, :binary])
  end

  @doc "Append one entry."
  def append(device, %{} = entry), do: IO.binwrite(device, [Jason.encode_to_iodata!(entry), ?\n])
end
