defmodule LoopyardRunner.Link.HandlerTest do
  # What the runner takes over Tether from a mothership: every message of
  # `Loopyard.Wire`'s, in the shapes `Loopyard.Wire.Shapes` gives them, and
  # nothing bigger, longer, out of range or not UTF-8 where text is meant.
  use ExUnit.Case, async: true

  alias LoopyardRunner.Link.Handler

  @peer %{id: nil, hello: nil, assigns: %{}, version: 1, pid: self()}
  @spec_ %{cmd: "claude", args: ["-p"], cwd: "/tmp", env: %{"A" => "b"}}
  @bad_utf8 <<0xC3>>

  # Taken: handed to `LoopyardRunner.Link` (not running here, so the cast
  # goes nowhere). Not understood: no clause matched, so Tether drops it.
  defp taken?(message) do
    Handler.handle_cast(message, @peer) == :ok
  rescue
    error in FunctionClauseError ->
      if error.module == Handler and error.function == :handle_cast,
        do: false,
        else: reraise(error, __STACKTRACE__)
  end

  test "every message a mothership sends is taken" do
    for message <- [
          {:start, "p1", @spec_},
          {:input, "p1", 1, "a line"},
          {:input, "p1", 1, <<0xFF, 0>>},
          {:stop, "p1"},
          {:ack, "p1", 7},
          {:resume, "p1", 0},
          {:peek, "p1", "toolu_1", "/tmp/claude-501/x/tasks/b1.output"},
          {:files, "abc"},
          {:file, "abc", "photo.jpg", <<1, 2, 3>>},
          {:unfile, "abc", "photo.jpg"},
          {:unfile, "abc", nil},
          {:unwelcome, 4},
          {:port_ready, "p1", 3000, ["http://localhost:4100"]},
          {:port_refused, "p1", 3000, "no free port"},
          {:proposed, "p1", "r1", {:ok, "Done: Name Bugs → Design."}},
          {:proposed, "p1", "r1", {:error, "Stopped."}},
          {:relay_at, "studio.loopyard.link:443"},
          {:relay_at, nil},
          {:link_at, ["10.0.1.77:4042", "[fe80::1]:4042", "studio.local:4042"]},
          {:link_at, []},
          {:refused, :needs_remote_access},
          {:removed, "Brad's Mac Studio"},
          {:set_login, true},
          {:set_login, false},
          {:set_awake, true},
          {:set_awake, false}
        ] do
      assert taken?(message), "refused #{inspect(message, limit: 5)}"
    end
  end

  test "nothing past a field's bounds, of the wrong type, or not UTF-8 is taken" do
    long = fn n -> :binary.copy("a", n) end

    for message <- [
          {:set_login, "yes"},
          {:set_login, nil},
          {:set_awake, "yes"},
          {:set_awake, nil},
          {:start, long.(257), @spec_},
          {:start, "p1", Map.put(@spec_, :cmd, long.(4_097))},
          {:start, "p1", Map.put(@spec_, :args, List.duplicate("a", 10_001))},
          {:start, "p1", Map.put(@spec_, :args, [long.(65_537)])},
          {:start, "p1", Map.put(@spec_, :args, [@bad_utf8])},
          {:start, "p1", Map.put(@spec_, :args, ["a" | "b"])},
          {:start, "p1", Map.put(@spec_, :env, %{long.(1_025) => "b"})},
          {:start, "p1", Map.put(@spec_, :env, %{"A" => long.(1_048_577)})},
          {:start, "p1", Map.put(@spec_, :env, %{:a => "b"})},
          {:start, "p1", Map.put(@spec_, :shell, true)},
          {:start, "p1", Map.delete(@spec_, :env)},
          {:start, @bad_utf8, @spec_},
          {:input, "p1", 0, "a line"},
          {:input, "p1", 1, :binary.copy("a", 96_000_001)},
          {:input, "p1", 1, ["a line"]},
          {:stop, 1},
          {:ack, "p1", Bitwise.bsl(1, 63)},
          {:resume, "p1", 1.0},
          {:peek, "p1", "r", long.(1_025)},
          {:unwelcome, "3"},
          {:port_ready, "p1", 65_536, []},
          {:port_ready, "p1", 3000, List.duplicate("u", 65)},
          {:port_ready, "p1", 3000, [@bad_utf8]},
          {:port_refused, "p1", 3000, long.(65_537)},
          {:files, long.(257)},
          {:file, "abc", "x", :binary.copy("a", 41_943_041)},
          {:unfile, "abc", 1},
          {:proposed, "p1", "r1", {:maybe, "x"}},
          {:proposed, "p1", "r1", {:ok, @bad_utf8}},
          {:relay_at, "no port"},
          {:refused, :something_else},
          {:removed, :studio},
          {:removed, @bad_utf8},
          {:relay_at, long.(301)},
          {:link_at, "10.0.1.77:4042"},
          {:link_at, ["10.0.1.77"]},
          {:link_at, ["10.0.1.77:4042", "no port"]},
          {:link_at, [long.(301) <> ":1"]},
          {:link_at, [@bad_utf8 <> ":1"]},
          {:link_at, List.duplicate("10.0.1.77:4042", 17)},
          {:link_at, ["10.0.1.77:4042" | "10.0.1.78:4042"]},
          {:output, "p1", 1, "a runner's own message"},
          {:start, "p1"},
          :start,
          "start"
        ] do
      refute taken?(message), "took #{inspect(message, limit: 5)}"
    end
  end
end
