defmodule LoopyardKernel.StoreTest do
  # The bundles on disk and the one state file: whole or not at all, the
  # owner's alone, and a trial found at start rolled back.
  use LoopyardKernel.Case, async: false

  import Bitwise

  @hash String.duplicate("ab", 32)

  defp mode(path), do: File.stat!(path).mode &&& 0o777

  test "the state is written beside its place and renamed, owner-only", %{home: home} do
    Store.put_state(%{Store.state() | "good" => @hash})
    file = Path.join([home, "kernel", "state.json"])
    assert mode(file) == 0o600
    assert mode(Path.dirname(file)) == 0o700
    refute File.exists?(file <> ".part")
    assert Store.state()["good"] == @hash
    # It is JSON: read with no atoms.
    assert {:ok, %{"good" => @hash}} = JSON.decode(File.read!(file))
  end

  test "a state file that cannot be read is an empty state, not a crash", %{home: home} do
    File.mkdir_p!(Path.join(home, "kernel"))
    File.write!(Path.join([home, "kernel", "state.json"]), "{not json")
    assert Store.state()["good"] == nil
    assert Store.state()["refused"] == %{}
  end

  test "a trial left over at start: refused, and the machine goes back to where it came from" do
    Store.put_state(%{
      Store.state()
      | "good" => "g",
        "trial" => %{"hash" => @hash, "from" => "g"}
    })

    assert {st, {:rolled_back, @hash, why}} = Store.boot()
    assert why =~ "stopped while it was on trial"
    assert st["trial"] == nil
    assert st["good"] == "g"
    assert st["refused"][@hash] == why
    # Kept: a second start sees no trial and the same refusal.
    assert {%{"refused" => %{@hash => ^why}}, nil} = Store.boot()
  end

  test "refusals are remembered, at most 32" do
    st = Enum.reduce(1..40, Store.state(), &Store.refuse(&2, "h#{&1}", "no"))
    assert map_size(Store.put_state(st)["refused"]) == 32
    assert map_size(Store.state()["refused"]) == 32
  end

  test "a bundle is unpacked only when it matches its hash and its manifest", %{home: home} do
    bundle = TestBundles.demo("good", Path.join(home, "out"))
    assert {:ok, mhash} = Store.install(bundle.hash, bundle.file)
    dir = Store.dir(bundle.hash)
    assert mode(dir) == 0o700
    assert mode(Path.join(dir, "manifest.json")) == 0o600
    assert {:ok, %{"name" => "demo-good"}} = Store.verify(bundle.hash, mhash)
    refute File.exists?(dir <> ".part")

    # Another hash: nothing is unpacked.
    other = String.duplicate("cd", 32)
    assert {:error, :hash_mismatch, _} = Store.install(other, bundle.file)
    refute File.exists?(Store.dir(other))

    # A file changed on disk afterwards is found before it runs.
    [beam | _] = Path.wildcard(Path.join(dir, "lib/demo_runner/ebin/*.beam"))
    File.write!(beam, "changed")
    assert {:error, text} = Store.verify(bundle.hash, mhash)
    assert text =~ "does not match"
    # And a manifest changed on disk.
    assert {:error, "its manifest changed on disk"} =
             Store.verify(bundle.hash, String.duplicate("0", 64))
  end

  test "unsafe paths and files the manifest does not list are refused", %{home: home} do
    for entries <- [
          [{"manifest.json", JSON.encode!(%{"files" => %{}})}, {"../escape", "x"}],
          [{"manifest.json", JSON.encode!(%{"files" => %{}})}, {"lib/x/ebin/extra.beam", "x"}],
          [{"manifest.json", JSON.encode!(%{"files" => %{}})}, {"/etc/x", "x"}],
          [{"manifest.json", "[]"}],
          [{"other.txt", "x"}]
        ] do
      file = Path.join(home, "bad-#{System.unique_integer([:positive])}.bundle")
      {:ok, tar} = :erl_tar.open(String.to_charlist(file), [:write, :compressed])
      for {n, b} <- entries, do: :ok = :erl_tar.add(tar, b, String.to_charlist(n), [])
      :ok = :erl_tar.close(tar)
      hash = Store.sha_file(file)
      assert {:error, :bad_bundle, _} = Store.install(hash, file), inspect(entries)
      refute File.exists?(Store.dir(hash))
    end

    refute File.exists?(Path.join(home, "escape"))
  end

  test "only good and previous are kept", %{home: home} do
    for h <- ["a", "b", "c"], do: File.mkdir_p!(Store.dir(h))
    Store.keep(["a", "c"])

    assert home
           |> Path.join("kernel/bundles/*")
           |> Path.wildcard()
           |> Enum.map(&Path.basename/1)
           |> Enum.sort() == ["a", "c"]
  end
end
