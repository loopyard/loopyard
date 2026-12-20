defmodule Keel.TransferTest do
  # A file a part at a time: cut off, it goes on from the last whole part;
  # never written through a link; the hash over the whole is the check.
  use Keel.Case, async: false

  @part 262_144

  defp parts(bin, from \\ 0) do
    fn n ->
      send(self(), {:asked, n})
      if n < from, do: flunk("part #{n} asked again")
      {:ok, binary_part(bin, n * @part, min(@part, byte_size(bin) - n * @part))}
    end
  end

  test "every part, in order, and progress after each", %{root: root} do
    bin = :crypto.strong_rand_bytes(3 * @part + 10)
    file = Path.join(root, "dl")
    told = fn progress -> send(self(), {:told, progress}) end
    assert :ok = Transfer.take(parts(bin), byte_size(bin), file, told: told)
    assert File.read!(file) == bin
    assert Bitwise.band(File.stat!(file).mode, 0o777) == 0o600
    for n <- 0..3, do: assert_received({:asked, ^n})
    assert_received {:told, {0, 4}}
    assert_received {:told, {4, 4}}
  end

  test "cut off, it resumes from the last whole part; anything else starts over", %{root: root} do
    bin = :crypto.strong_rand_bytes(5 * @part)
    file = Path.join(root, "dl")

    cut = fn
      n when n < 2 -> parts(bin).(n)
      _n -> {:error, :closed}
    end

    assert {:error, :cut, text} = Transfer.take(cut, byte_size(bin), file)
    assert text =~ "part 3 of 5"
    assert File.stat!(file).size == 2 * @part

    assert :ok = Transfer.take(parts(bin, 2), byte_size(bin), file, resume: true)
    assert File.read!(file) == bin

    # Not said to be the same bytes, or half a part: from the start.
    File.write!(file, binary_part(bin, 0, @part + 4))
    assert :ok = Transfer.take(parts(bin), byte_size(bin), file, resume: true)
    assert_received {:asked, 0}
    assert File.read!(file) == bin
  end

  test "a link where the part file goes is not written through", %{root: root} do
    target = Path.join(root, "elsewhere")
    File.write!(target, :binary.copy("x", @part))
    file = Path.join(root, "dl")
    File.ln_s!(target, file)
    bin = :crypto.strong_rand_bytes(2 * @part)
    assert :ok = Transfer.take(parts(bin), byte_size(bin), file, resume: true)
    assert File.read!(target) == :binary.copy("x", @part)
    assert {:ok, %File.Stat{type: :regular}} = File.lstat(file)
    assert File.read!(file) == bin
  end

  test "a part file others may read is not taken up", %{root: root} do
    bin = :crypto.strong_rand_bytes(2 * @part)
    file = Path.join(root, "dl")
    File.write!(file, binary_part(bin, 0, @part))
    File.chmod!(file, 0o644)
    assert :ok = Transfer.take(parts(bin), byte_size(bin), file, resume: true)
    assert_received {:asked, 0}
  end

  test "a part not its size, or gone, stops it", %{root: root} do
    bin = :crypto.strong_rand_bytes(2 * @part)
    short = fn _n -> {:ok, "short"} end
    assert {:error, :bad, _} = Transfer.take(short, byte_size(bin), Path.join(root, "a"))
    gone = fn _n -> {:error, :gone} end
    assert {:error, :gone, _} = Transfer.take(gone, byte_size(bin), Path.join(root, "b"))
  end

  test "serving: parts of a file by number, none past its end", %{root: root} do
    file = Path.join(root, "f")
    bin = :crypto.strong_rand_bytes(@part + 5)
    File.write!(file, bin)
    assert {:ok, first} = Transfer.part(file, byte_size(bin), 0)
    assert first == binary_part(bin, 0, @part)
    assert {:ok, <<_::binary-size(5)>>} = Transfer.part(file, byte_size(bin), 1)
    assert {:error, :no_such_part} = Transfer.part(file, byte_size(bin), 2)
    assert {:error, :no_such_part} = Transfer.part(file, byte_size(bin), -1)
    assert {:error, :no_such_part} = Transfer.part(Path.join(root, "none"), 10, 0)
  end
end
