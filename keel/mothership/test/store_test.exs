defmodule Keel.StoreTest do
  # The bundles on disk and the one state file: whole or not at all, the
  # owner's alone, and a trial found at start rolled back. What a hostile
  # mothership could put in a bundle is refused before it is unpacked.
  use Keel.Case, async: false

  import Bitwise

  @hash String.duplicate("ab", 32)

  defp mode(path), do: File.stat!(path).mode &&& 0o777

  setup %{store: store} do
    :ok = Store.usable(store)
    :ok
  end

  test "the state is written beside its place and renamed, owner-only", %{store: store} do
    Store.put_state(store, %{Store.state(store) | "good" => @hash})
    file = Path.join(store, "state.json")
    assert mode(file) == 0o600
    assert mode(store) == 0o700
    assert Path.wildcard(file <> ".part*") == []
    assert {:ok, %{"good" => @hash}} = JSON.decode(File.read!(file))
  end

  test "a state file that cannot be read, or is a link, is an empty state", %{
    store: store,
    root: root
  } do
    File.write!(Path.join(store, "state.json"), "{not json")
    assert Store.state(store)["good"] == nil
    other = Path.join(root, "other.json")
    File.write!(other, JSON.encode!(%{"good" => @hash}))
    File.rm!(Path.join(store, "state.json"))
    File.ln_s!(other, Path.join(store, "state.json"))
    assert Store.state(store)["good"] == nil
  end

  test "a store that is a link, or others may write to, is not used", %{root: root} do
    open = Path.join(root, "open")
    File.mkdir_p!(open)
    File.chmod!(open, 0o777)
    assert {:error, text} = Store.usable(open)
    assert text =~ "others may write"
    link = Path.join(root, "link")
    File.ln_s!(open, link)
    assert {:error, _} = Store.usable(link)
  end

  test "refusals are remembered, at most 32", %{store: store} do
    st = Enum.reduce(1..40, Store.state(store), &Store.refuse(&2, "h#{&1}", "no"))
    assert map_size(Store.put_state(store, st)["refused"]) == 32
  end

  test "a bundle is unpacked only when it matches its hash and its manifest", %{
    store: store,
    out: out
  } do
    bundle = TestBundles.demo("good", out)
    assert {:ok, mhash} = Store.install(store, bundle.layer, bundle.file)
    dir = Store.dir(store, bundle.layer)
    assert mode(dir) == 0o700
    assert mode(Path.join(dir, "manifest.json")) == 0o600
    assert {:ok, %{"name" => "demo-good"}} = Store.verify(store, bundle.layer, mhash)
    assert Path.wildcard(dir <> ".part*") == []

    # Installed again (two starts at once): the same, nothing left over.
    assert {:ok, ^mhash} = Store.install(store, bundle.layer, bundle.file)
    assert Path.wildcard(dir <> ".part*") == []

    other = String.duplicate("cd", 32)
    assert {:error, :hash_mismatch, _} = Store.install(store, other, bundle.file)
    refute File.exists?(Store.dir(store, other))

    [beam | _] = Path.wildcard(Path.join(dir, "lib/demo_app/ebin/*.beam"))
    File.write!(beam, "changed")
    assert {:error, text} = Store.verify(store, bundle.layer, mhash)
    assert text =~ "does not match"

    assert {:error, "its manifest changed"} =
             Store.verify(store, bundle.layer, String.duplicate("0", 64))

    # A file swapped for a link is not read through.
    File.rm!(beam)
    File.ln_s!(bundle.file, beam)
    assert {:error, _} = Store.verify(store, bundle.layer, mhash)
  end

  defp bad(root, entries) do
    file =
      TestBundles.write(
        Path.join(root, "bad-#{System.unique_integer([:positive])}.bundle"),
        entries
      )

    {file, Transfer.sha_file(file)}
  end

  defp manifest(files, more \\ %{}) do
    JSON.encode!(
      Map.merge(
        %{
          "apps" => ["demo_app"],
          "files" => Map.new(files, fn {n, b} -> {n, Transfer.sha(b)} end)
        },
        more
      )
    )
  end

  test "a hostile bundle: unsafe names, unlisted files, a bad manifest", %{
    store: store,
    root: root
  } do
    beam = {"lib/demo_app/ebin/x.beam", "x"}

    for entries <- [
          [{"manifest.json", manifest([])}, {"../escape", "x"}],
          [{"manifest.json", manifest([])}, beam],
          [{"manifest.json", manifest([])}, {"/etc/x", "x"}],
          [
            {"manifest.json", manifest([{"lib/demo_app/ebin/./x.beam", "x"}])},
            {"lib/demo_app/ebin/./x.beam", "x"}
          ],
          [
            {"manifest.json", manifest([{"lib/other/ebin/x.beam", "x"}])},
            {"lib/other/ebin/x.beam", "x"}
          ],
          [{"manifest.json", manifest([{"etc/x", "x"}])}, {"etc/x", "x"}],
          [{"manifest.json", manifest([beam], %{"apps" => ["Demo"]})}, beam],
          [{"manifest.json", manifest([beam], %{"start" => ["kernel"]})}, beam],
          [{"manifest.json", manifest([beam], %{"enter" => "os"})}, beam],
          [
            {"manifest.json", manifest([beam], %{"apps" => List.duplicate("demo_app", 65)})},
            beam
          ],
          [{"manifest.json", "[]"}],
          [{"other.txt", "x"}]
        ] do
      {file, hash} = bad(root, entries)
      assert {:error, :bad_bundle, _} = Store.install(store, hash, file), inspect(entries)
      refute File.exists?(Store.dir(store, hash))
    end

    refute File.exists?(Path.join(root, "escape"))
  end

  test "a bundle that unpacks to more than it may is refused before it is unpacked", %{
    store: store,
    root: root
  } do
    # 300 MB of zeroes is a few hundred KB packed.
    file = Path.join(root, "bomb.bundle")
    {:ok, tar} = :erl_tar.open(String.to_charlist(file), [:write, :compressed])
    zeroes = Path.join(root, "zeroes")
    {:ok, io} = File.open(zeroes, [:write, :raw])
    for _ <- 1..300, do: :ok = IO.binwrite(io, :binary.copy(<<0>>, 1_048_576))
    File.close(io)
    :ok = :erl_tar.add(tar, String.to_charlist(zeroes), ~c"lib/demo_app/priv/zeroes", [])
    :ok = :erl_tar.close(tar)
    File.rm!(zeroes)
    assert {:error, :bad_bundle, text} = Store.install(store, Transfer.sha_file(file), file)
    assert text =~ "unpacks to more than"
  end

  test "a bundle shipped with the kernel is taken in once", %{store: store, out: out} do
    bundle = TestBundles.demo("good", out)
    assert {:ok, hash, mhash} = Store.seed(store, bundle.file)
    assert hash == bundle.layer
    dir = Store.dir(store, hash)
    stamp = File.stat!(Path.join(dir, "manifest.json")).mtime
    assert {:ok, ^hash, ^mhash} = Store.seed(store, bundle.file)
    assert File.stat!(Path.join(dir, "manifest.json")).mtime == stamp
  end

  test "only what is named is kept; a folder half unpacked just now is left", %{store: store} do
    [a, b, c] = for x <- ["a", "b", "c"], do: String.duplicate(x, 64)
    for h <- [a, b, c], do: File.mkdir_p!(Store.dir(store, h))
    fresh = Store.dir(store, b) <> ".part-7"
    stale = Store.dir(store, b) <> ".part-8"
    for d <- [fresh, stale], do: File.mkdir_p!(d)
    File.touch!(stale, System.os_time(:second) - 7_200)
    File.mkdir_p!(Path.join(store, "downloads"))
    for h <- [a, b], do: File.write!(Store.download(store, h), "x")
    Store.prune(store, [a, c], [a])

    left = store |> Path.join("bundles/*") |> Path.wildcard() |> Enum.map(&Path.basename/1)
    assert Enum.sort(left) == [a, Path.basename(fresh), c]
    assert Path.wildcard(Path.join(store, "downloads/*")) == [Store.download(store, a)]
  end

  test "a file made only if absent is never replaced, and is owner-only", %{store: store} do
    path = Path.join(store, "id.pem")
    assert :ok = Keel.Store.create_private(path, "first")
    assert {:error, :eexist} = Keel.Store.create_private(path, "second")
    assert File.read!(path) == "first"
    assert Bitwise.band(File.stat!(path).mode, 0o777) == 0o600
    assert Path.wildcard(path <> ".part-*") == []

    # Racing: one wins, every other is told so, and nothing is left over.
    results =
      1..8
      |> Enum.map(fn n ->
        Task.async(fn -> Keel.Store.create_private(path <> "2", "#{n}") end)
      end)
      |> Enum.map(&Task.await/1)

    assert Enum.count(results, &(&1 == :ok)) == 1
    assert Path.wildcard(path <> "2.part-*") == []
  end
end
