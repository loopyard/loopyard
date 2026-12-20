defmodule LoopyardKernel.TransferTest do
  # A bundle a part at a time: cut off, it goes on from the last whole part;
  # the hash over the whole is the check.
  use LoopyardKernel.Case, async: false

  @part 262_144

  defp parts(bin, from \\ 0) do
    fn n ->
      send(self(), {:asked, n})
      if n < from, do: flunk("part #{n} asked again")
      {:ok, {:part, n, binary_part(bin, n * @part, min(@part, byte_size(bin) - n * @part))}}
    end
  end

  test "every part, in order, and progress after each", %{home: home} do
    bin = :crypto.strong_rand_bytes(3 * @part + 10)
    file = Path.join(home, "dl")
    told = fn progress -> send(self(), {:told, progress}) end
    assert :ok = Transfer.fetch(parts(bin), byte_size(bin), file, told)
    assert File.read!(file) == bin
    for n <- 0..3, do: assert_received({:asked, ^n})
    assert_received {:told, {0, 4}}
    assert_received {:told, {4, 4}}
  end

  test "cut off, it resumes from the last whole part; a half part is dropped", %{home: home} do
    bin = :crypto.strong_rand_bytes(5 * @part)
    file = Path.join(home, "dl")

    cut = fn
      n when n < 2 -> parts(bin).(n)
      _n -> {:error, :closed}
    end

    assert {:error, text} = Transfer.fetch(cut, byte_size(bin), file)
    assert text =~ "part 3 of 5"
    assert File.stat!(file).size == 2 * @part

    for n <- 0..1, do: assert_received({:asked, ^n})
    # Half a part written by something that died mid-write is cut away.
    File.write!(file, "half", [:append])
    assert :ok = Transfer.fetch(parts(bin, 2), byte_size(bin), file)
    refute_received {:asked, 0}
    assert File.read!(file) == bin
    assert Store.sha_file(file) == Store.sha(bin)
  end

  test "a part that is not the one asked for, or not its size, stops it", %{home: home} do
    bin = :crypto.strong_rand_bytes(2 * @part)

    wrong_n = fn n -> {:ok, {:part, n + 1, binary_part(bin, 0, @part)}} end
    assert {:error, _} = Transfer.fetch(wrong_n, byte_size(bin), Path.join(home, "a"))

    short = fn n -> {:ok, {:part, n, "short"}} end
    assert {:error, _} = Transfer.fetch(short, byte_size(bin), Path.join(home, "b"))
  end

  test "bytes that do not match the hash are refused whole", %{home: home} do
    bundle = TestBundles.demo("good", Path.join(home, "out"))
    bin = File.read!(bundle.file)

    flipped =
      :binary.part(bin, 0, 100) <>
        <<:binary.at(bin, 100) |> Bitwise.bxor(1)>> <>
        :binary.part(bin, 101, byte_size(bin) - 101)

    file = Path.join(home, "dl")
    assert :ok = Transfer.fetch(parts(flipped), byte_size(flipped), file)
    assert {:error, :hash_mismatch, _} = Store.install(bundle.hash, file)
    refute File.exists?(Store.dir(bundle.hash))
  end
end
