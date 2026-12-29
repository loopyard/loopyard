defmodule LoopyardRunner.PackLevelTest do
  # What does not get smaller is not deflated: that is slower than a link.
  use ExUnit.Case, async: false

  alias LoopyardRunner.Pack
  alias LoopyardRunner.Pack.{Driver.Posix, Sender}

  @moduletag :tmp_dir

  # The levels a pack of these files went at, how many bytes came out, and
  # what a reader that knows nothing of levels makes of them.
  defp packed(tmp, files) do
    for {name, bytes} <- files, do: File.write!(Path.join(tmp, name), bytes)
    was = Application.get_env(:loopyard_runner, :roots)

    on_exit(fn ->
      if was,
        do: Application.put_env(:loopyard_runner, :roots, was),
        else: Application.delete_env(:loopyard_runner, :roots)
    end)

    Application.put_env(:loopyard_runner, :roots, [tmp])
    me = self()

    out = fn bytes ->
      send(me, {:out, elem(Process.get({Sender, :level}), 0), bytes})
      :ok
    end

    {:ok, _} = Pack.pack(Posix, [{:tree, "", [{tmp, []}], %{}}], out, answer())
    got = gather([])
    z = :zlib.open()
    :zlib.inflateInit(z)
    plain = z |> :zlib.inflate(for({_, b} <- got, do: b)) |> IO.iodata_to_binary()
    {got |> Enum.map(&elem(&1, 0)) |> Enum.dedup(), sum(got), plain}
  end

  defp answer, do: fn -> {:ok, ~s({"have":[],"parts":[]}\n)} end
  defp sum(got), do: Enum.sum(for {_, b} <- got, do: byte_size(b))

  defp gather(got) do
    receive do
      {:out, level, bytes} -> gather([{level, bytes} | got])
    after
      0 -> Enum.reverse(got)
    end
  end

  test "random bytes go as they are, and arrive the same", %{tmp_dir: tmp} do
    bytes = :crypto.strong_rand_bytes(5_000_000)
    {levels, size, plain} = packed(tmp, %{"a" => bytes})
    assert 0 in levels
    assert size < 5_020_000
    # All of it is in there, piece by piece.
    assert byte_size(plain) > 5_000_000
    assert plain =~ binary_part(bytes, 4_900_000, 50_000)
  end

  test "text is deflated, also after something that was not", %{tmp_dir: tmp} do
    text = String.duplicate("a line of text that is much like the next one\n", 300_000)
    assert {[1], size, _} = packed(tmp, %{"a" => text})
    assert size < 1_000_000

    random = :crypto.strong_rand_bytes(2_000_000)
    {levels, size, _} = packed(tmp, %{"a" => random, "b" => text <> text})
    assert [_, 0, 1 | _] = Enum.dedup([1 | levels])
    # Eight megabytes of it at most go as they are.
    assert size < 12_000_000
  end
end
