defmodule Loopyard.ActivityTest do
  # What moves an agent's place in the list: its work, not its waking or
  # going to rest.
  use ExUnit.Case, async: true

  alias Loopyard.Agents.Log

  test "the person's words and Claude's work count; notes and start-up do not" do
    assert Log.activity?(%{"k" => "in", "m" => %{}})
    refute Log.activity?(%{"k" => "in", "ly" => true})
    refute Log.activity?(%{"k" => "in", "ly" => "rebuild"})
    assert Log.activity?(%{"k" => "out", "m" => %{"type" => "assistant"}})
    assert Log.activity?(%{"k" => "out", "m" => %{"type" => "result"}})
    refute Log.activity?(%{"k" => "out", "m" => %{"type" => "system"}})
    refute Log.activity?(%{"k" => "note", "e" => "exited"})
  end

  test "the last activity skips the notes after it" do
    entries = [
      %{"k" => "in", "t" => 1},
      %{"k" => "out", "m" => %{"type" => "result"}, "t" => 2},
      %{"k" => "note", "e" => "exited", "t" => 3},
      %{"k" => "note", "e" => "gone", "t" => 4}
    ]

    assert Log.last_activity(entries) == 2
    assert Log.last_activity([%{"k" => "note", "t" => 1}]) == nil
  end
end
