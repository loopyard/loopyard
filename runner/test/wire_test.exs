defmodule Loopyard.WireTest do
  use ExUnit.Case, async: true

  alias Loopyard.Wire

  @spec_ %{cmd: "claude", args: ["-p"], cwd: "/tmp", env: %{"A" => "b"}}

  @to_runner [
    {:start, "p1", @spec_},
    {:input, "p1", 1, "a line"},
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
    {:tcp_open, 17, "p1", 3000},
    {:proposed, "p1", "r1", {:ok, "Done: Name Bugs → Design."}},
    {:proposed, "p1", "r1", {:error, "Stopped."}}
  ]

  @to_mothership [
    {:hello, "mac", 3, [{"p1", 3, 4242}], %{"os" => "unix/darwin", "claude" => nil}},
    {:started, "p1", 4242},
    {:start_failed, "p1", "no such folder"},
    {:output, "p1", 1, ~s({"type":"system"})},
    {:taken, "p1", 1},
    {:exited, "p1", 2, 0, ""},
    {:gone, "p1"},
    {:peeked, "p1", "toolu_1", "a line\n"},
    {:peeked, "p1", "toolu_1", nil},
    {:vitals, %{"load" => [0.5, 0.4, 0.3], "procs" => [%{"id" => "p1", "exited" => false}]}},
    {:ports, [{"p1", 3000, %{"name" => "web", "pid" => 4243, "command" => "node"}}]},
    {:port_opened, "p1", 3000, %{"name" => "web"}},
    {:port_closed, "p1", 3000},
    {:propose, "p1", "r1", %{"kind" => "do", "action" => "rename", "value" => "Design"}}
  ]

  # A connection carried over the link sounds the same from either end.
  @both [{:tcp_data, 17, <<0, 1, 2>>}, {:tcp_ack, 17}, {:tcp_close, 17}]

  test "every message survives the trip in its own direction" do
    for term <- @to_runner,
        do: assert({:ok, term} == Wire.decode_from_mothership(Wire.encode(term)))

    for term <- @to_mothership,
        do: assert({:ok, term} == Wire.decode_from_runner(Wire.encode(term)))
  end

  test "a carried connection's messages go both ways, and a piece has a ceiling" do
    for term <- @both do
      assert {:ok, term} == Wire.decode_from_mothership(Wire.encode(term))
      assert {:ok, term} == Wire.decode_from_runner(Wire.encode(term))
    end

    big = {:tcp_data, 1, :binary.copy("x", 1_048_577)}
    assert :error == Wire.decode_from_runner(Wire.encode(big))
    assert :error == Wire.decode_from_runner(Wire.encode({:tcp_data, "1", "x"}))

    assert :error ==
             Wire.decode_from_runner(Wire.encode({:port_opened, "p", 1, %{"x" => self()}}))

    assert :error == Wire.decode_from_runner(Wire.encode({:propose, "p", "r", %{"x" => self()}}))

    assert :error ==
             Wire.decode_from_mothership(Wire.encode({:proposed, "p", "r", {:maybe, "x"}}))
  end

  test "a message is refused in the wrong direction" do
    for term <- @to_runner, do: assert(:error == Wire.decode_from_runner(Wire.encode(term)))

    for term <- @to_mothership,
        do: assert(:error == Wire.decode_from_mothership(Wire.encode(term)))
  end

  test "shapes outside the vocabulary are refused" do
    refused = [
      {:eval, "System.halt()"},
      {:start, "p1", %{cmd: "x", args: [1], cwd: "/", env: %{}}},
      {:start, "p1", %{cmd: "x", args: [], cwd: "/", env: %{"A" => 1}}},
      {:input, :p1, 1, "x"},
      # An input line without its number, as version 1 sent it.
      {:input, "p1", "x"},
      {:input, "p1", 0, "x"},
      {:ack, "p1", "7"},
      "just a string",
      nil
    ]

    for term <- refused, do: assert(:error == Wire.decode_from_mothership(Wire.encode(term)))
  end

  test "a runner cannot send pids, funs or atoms in its free-form maps" do
    assert :error == Wire.decode_from_runner(Wire.encode({:vitals, %{"pid" => self()}}))
    assert :error == Wire.decode_from_runner(Wire.encode({:vitals, %{"fun" => fn -> :ok end}}))
    assert :error == Wire.decode_from_runner(Wire.encode({:vitals, %{"status" => :running}}))
    assert :error == Wire.decode_from_runner(Wire.encode({:hello, "m", 1, [], %{os: "darwin"}}))
  end

  test "an atom this node has never seen is refused, not created" do
    name = "never_seen_" <> Integer.to_string(System.unique_integer([:positive]))
    # A hand-built external term: version 131, SMALL_ATOM_UTF8_EXT (119), length, name.
    frame = <<131, 119, byte_size(name), name::binary>>

    assert :error == Wire.decode_from_runner(frame)
    assert_raise ArgumentError, fn -> String.to_existing_atom(name) end
  end

  test "bytes that are not a term are refused" do
    assert :error == Wire.decode_from_runner("not a term")
    assert :error == Wire.decode_from_mothership(<<131, 255, 0>>)
    assert :error == Wire.decode_from_mothership(:not_a_binary)
  end
end
