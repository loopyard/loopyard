defmodule Loopyard.Arriving do
  @moduledoc """
  A file on its way up from a page, kept as it comes, so a link that drops
  loses nothing: the page asks how much is here (`have/3`) and sends the rest
  (`LoopyardWeb.ArrivingController`, assets/js/uploads.js). One folder per
  agent and person, as `Loopyard.Attached`. What was never finished goes after
  two days.
  """

  @max 80_000_000
  @days 2

  def max, do: @max

  @doc """
  The name a file arrives under: the same file given again, by a page loaded
  again or joined again, finds what came before. `taken` are names this page
  already uses, for two files that look alike.
  """
  def key(name, size, modified, taken \\ []) do
    base =
      :sha256
      |> :crypto.hash(:erlang.term_to_binary({name, size, modified}))
      |> Base.encode16(case: :lower)
      |> binary_part(0, 32)

    Stream.iterate(0, &(&1 + 1))
    |> Stream.map(&(base <> Base.encode16(<<&1>>, case: :lower)))
    |> Enum.find(&(&1 not in taken))
  end

  def key?(key), do: is_binary(key) and key =~ ~r/\A[0-9a-f]{34}\z/

  def path(id, by, key), do: Path.join(dir(id, by), key)

  defp dir(id, by) do
    who = :sha256 |> :crypto.hash(by || "") |> Base.encode16(case: :lower) |> binary_part(0, 16)
    Loopyard.path(["agents", id, "arriving", who])
  end

  @doc """
  How many bytes of it are here. `print` is a fingerprint of what the page has:
  a different file under the same name starts from nothing.
  """
  def have(id, by, key, print) do
    path = path(id, by, key)

    if File.read(path <> ".print") == {:ok, print} do
      size(path)
    else
      File.mkdir_p!(Path.dirname(path))
      File.rm(path)
      File.write!(path <> ".print", print)
      0
    end
  end

  def size(path) do
    case File.stat(path) do
      {:ok, %{size: size}} -> size
      _ -> 0
    end
  end

  @doc """
  The one writer of a file. A request the link dropped can still be waiting
  for bytes that never come: the newer one takes its place.
  """
  def claim(path) do
    case Registry.register(__MODULE__.Writers, path, nil) do
      {:ok, _} ->
        :ok

      {:error, {:already_registered, pid}} when pid != self() ->
        ref = Process.monitor(pid)
        Process.exit(pid, :shutdown)

        receive do
          {:DOWN, ^ref, _, _, _} -> :ok
        after
          2_000 -> Process.demonitor(ref, [:flush])
        end

        Process.sleep(5)
        claim(path)

      _ ->
        :ok
    end
  end

  def release(path), do: Registry.unregister(__MODULE__.Writers, path)

  def forget(id, by, key) do
    path = path(id, by, key)
    File.rm(path)
    File.rm(path <> ".print")
    :ok
  end

  @doc "Let go of what nobody came back for."
  def sweep(id, by) do
    old = System.os_time(:second) - @days * 86_400
    dir = dir(id, by)

    with {:ok, names} <- File.ls(dir) do
      for name <- names,
          path = Path.join(dir, name),
          {:ok, %{mtime: at}} when at < old <- [File.stat(path, time: :posix)],
          do: File.rm(path)
    end

    :ok
  end
end
