defmodule LoopyardRunner.Pack.Away do
  @moduledoc """
  Folders a pack wrote that are not wanted after all, taken away.

  Removing a large folder takes a while (a hundred thousand files, tens of
  seconds), and whoever asked is not kept waiting for it, nor may what was
  asked for next find it in its way. So a folder is first renamed, in one
  step, to a name of its own (`.loopyard-leaving-<random>`), beside what was
  there before the move, and only then removed.

  Each is written down (`moves/leaving/` in the runner's folder) before it
  is renamed, so a runner stopped in the middle removes the rest of it as it
  starts (`sweep/0`).
  """

  @name ".loopyard-leaving-"

  @doc """
  Take away what is at `path`. It is out of the way when this returns, and
  removed after, in a process of its own: whoever asked may be stopped
  meanwhile. (A file, a link and anything in a `.git` folder, where git
  would take a renamed one for its own, are small: removed when this
  returns.)

  `parents` are the folders the move made above it: it is put above those,
  so they can go as well.
  """
  def take(path, parents \\ []) do
    asked = self()
    ref = make_ref()

    {:ok, pid} =
      Task.Supervisor.start_child(LoopyardRunner.Kept, fn ->
        aside = put(path, parents)
        send(asked, {ref, :out_of_the_way})
        remove(aside)
      end)

    watch = Process.monitor(pid)

    receive do
      {^ref, :out_of_the_way} -> Process.demonitor(watch, [:flush])
      {:DOWN, ^watch, _, _, _} -> :ok
    end

    :ok
  end

  defp put(path, parents) do
    case File.lstat(path) do
      {:ok, %File.Stat{type: :directory, mode: mode}} ->
        if ".git" in Path.split(path), do: remove_all(path), else: aside(path, mode, parents)

      {:ok, _} ->
        File.rm(path)
        nil

      {:error, _} ->
        nil
    end
  end

  defp aside(path, mode, parents) do
    aside = Path.join(outside(Path.dirname(path), parents), @name <> random())
    File.mkdir_p!(dir())
    File.write!(note(aside), aside)
    # A folder that may not be written to may not be moved either.
    File.chmod(path, Bitwise.bor(Bitwise.band(mode, 0o7777), 0o700))

    case File.rename(path, aside) do
      :ok ->
        aside

      {:error, _} ->
        File.rm(note(aside))
        remove_all(path)
    end
  end

  defp remove(nil), do: :ok

  defp remove(aside) do
    remove_all(aside)
    if not there?(aside), do: File.rm(note(aside))
    :ok
  end

  @doc "Go on removing what was still there when the runner last stopped."
  def sweep do
    for aside <- left(),
        do: Task.Supervisor.start_child(LoopyardRunner.Kept, fn -> remove(aside) end)

    :ok
  end

  @doc "Wait until all of it is removed, for at most `ms`."
  def wait(ms) do
    cond do
      left() == [] ->
        :ok

      ms <= 0 ->
        {:error, :timeout}

      true ->
        Process.sleep(50)
        wait(ms - 50)
    end
  end

  @doc "What is still to be removed here."
  def left do
    for file <- Path.wildcard(Path.join(dir(), @name <> "*"), match_dot: true),
        {:ok, aside} <- [File.read(file)],
        # Only ever a folder this module named.
        Path.basename(aside) == Path.basename(file),
        do: aside
  end

  @doc false
  # A folder in it that may not be written to keeps what is in it: opened
  # up, and tried again.
  def remove_all(path) do
    with {:error, _, _} <- File.rm_rf(path) do
      open_up(path)
      File.rm_rf(path)
    end

    nil
  end

  defp open_up(path) do
    with {:ok, %File.Stat{type: :directory}} <- File.lstat(path) do
      File.chmod(path, 0o700)
      with {:ok, names} <- File.ls(path), do: Enum.each(names, &open_up(Path.join(path, &1)))
    end
  end

  defp outside(dir, parents),
    do: if(dir in parents, do: outside(Path.dirname(dir), parents), else: dir)

  defp there?(path), do: match?({:ok, _}, File.lstat(path))
  defp dir, do: Path.join([LoopyardRunner.state_dir(), "moves", "leaving"])
  defp note(aside), do: Path.join(dir(), Path.basename(aside))
  defp random, do: Base.encode32(:crypto.strong_rand_bytes(10), case: :lower, padding: false)
end
