defmodule LoopyardRunner.Pty do
  @moduledoc """
  `loopyard-pty`, the small C program that makes a terminal, which Erlang
  cannot (`c_src/loopyard_pty.c`, built with the runner into its `priv`
  by `mix compile`, so it is packed into the program and cut into the
  runner bundle like any other file of the runner's).

  It speaks frames on its stdin and stdout, as a port opened with
  `{:packet, 4}` reads and writes them: a kind byte, then what goes with
  it (`d` bytes, `r` rows and columns as two 16-bit numbers, `a` a
  32-bit count of output passed on).

  A bundle's files are unpacked owner-only and not executable
  (`Keel.Store`), so a helper that cannot be run where it is is copied,
  once, into a private folder of the runner's own, named by its hash
  (`path/1`): the bundle was checked against its hash before any of it
  was loaded, and the copy is of those checked bytes.
  """

  import Bitwise

  @name "loopyard-pty"

  @doc """
  The helper, ready to run: `{:ok, path}`, or `:error` when this runner
  was built without one (no C compiler where it was built, or a system
  it does not build on). `dir` is the private folder a copy goes into
  when the helper cannot be run in place.
  """
  def path(dir \\ LoopyardRunner.state_dir()), do: helper(@name, dir)

  @doc """
  A helper of the runner's `priv` by `name`, ready to run, as `path/1`.
  `always_copy: true` runs it from the private copy even when it could
  run in place: for a helper that outlives the runner
  (`LoopyardRunner.Keeper`), whose program folder may be gone by then.
  """
  def helper(name, dir, opts \\ []) do
    case :code.priv_dir(:loopyard_runner) do
      priv when is_list(priv) -> path_for(Path.join(List.to_string(priv), name), dir, opts)
      _ -> :error
    end
  end

  @doc false
  # The helper at `source`, run in place when it can be, else from a copy
  # in `dir`.
  def path_for(source, dir, opts \\ []) do
    copy? = Keyword.get(opts, :always_copy, false)

    case File.stat(source) do
      {:ok, %File.Stat{type: :regular, mode: mode}} when (mode &&& 0o100) != 0 and not copy? ->
        {:ok, source}

      {:ok, %File.Stat{type: :regular}} ->
        copy(source, dir)

      _ ->
        :error
    end
  end

  @doc "Whether this runner carries the helper at all (`name`, by default this one)."
  def carried?(name \\ @name) do
    case :code.priv_dir(:loopyard_runner) do
      priv when is_list(priv) -> File.regular?(Path.join(List.to_string(priv), name))
      _ -> false
    end
  end

  defp copy(source, dir) do
    bytes = File.read!(source)
    hash = :sha256 |> :crypto.hash(bytes) |> Base.encode16(case: :lower) |> binary_part(0, 16)
    bin = Path.join(dir, "bin")
    target = Path.join(bin, "#{Path.basename(source)}-#{hash}")

    if File.regular?(target) and File.read!(target) == bytes do
      {:ok, target}
    else
      File.mkdir_p!(bin)
      File.chmod!(bin, 0o700)
      part = target <> ".#{System.unique_integer([:positive])}"
      File.write!(part, bytes, [:exclusive])
      File.chmod!(part, 0o700)
      File.rename!(part, target)
      {:ok, target}
    end
  rescue
    _ -> :error
  end

  @doc """
  Start the helper with `args` as a port of the calling process: frames
  in and out, its exit status when it ends.
  """
  def open(args, opts \\ []) do
    with {:ok, exe} <- path(Keyword.get(opts, :dir, LoopyardRunner.state_dir())) do
      {:ok,
       Port.open({:spawn_executable, String.to_charlist(exe)}, [
         :binary,
         :exit_status,
         {:packet, 4},
         {:args, args},
         {:env, Keyword.get(opts, :env, [])}
       ])}
    end
  rescue
    _ -> :error
  end

  @doc "Bytes for the helper."
  def data(port, bytes), do: command(port, ["d", bytes])

  @doc "A new size for the terminal."
  def size(port, rows, cols),
    do: command(port, ["r", <<clamp(rows)::16, clamp(cols)::16>>])

  @doc "Room for `n` more bytes of output."
  def taken(port, n) when n > 0, do: command(port, ["a", <<n::32>>])

  defp command(port, frame) do
    Port.command(port, frame)
    :ok
  rescue
    ArgumentError -> :closed
  end

  @doc "A size as the helper takes it: 1 to 1000."
  def clamp(n) when is_integer(n), do: n |> max(1) |> min(1000)
end
