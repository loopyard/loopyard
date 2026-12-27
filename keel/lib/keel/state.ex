defmodule Keel.State do
  @moduledoc """
  A layer's files whose format may change, and changing it so that it can
  be undone.

  A layer that keeps such files says so in its manifest:

      "state" => %{"name" => "thing", "version" => 3, "reads" => [2, 3],
                   "migrate" => "Elixir.Thing.State"}

  `version` is the format it writes, `reads` the formats it can start from
  (its own among them), and `migrate` the module that changes an older one
  into its own:

      @behaviour Keel.State

      # Every file it will change, make or remove, as paths in the host's
      # state folder: a file, a folder (all of it), or one not there yet.
      def touches(from, context), do: ["ledger.json", "queue"]

      # From `from` to `version`, in `context.state_dir`.
      def migrate(from, context), do: :ok

  The boot layer keeps one number per name (1 until a migration says
  otherwise) and knows no format. When a layer's `version` is newer than
  the number, then after the layer's code is loaded and before any of it
  starts: the files it `touches` are copied aside (`snapshot/` in the
  store), and only then `migrate/2` runs. The copy stays until the stack is
  called good; going back puts it back (`restore/2`) before the old stack
  starts, so old code never meets state written by the new. What was
  written to those files meanwhile is lost with the stack that wrote it.

  Every step may be cut short and done again: a copy counts only once its
  index is written, which is after the last file is copied, and it is let
  go of only once everything is back. A migration that was cut short is
  always undone, never gone on with.

  There is no migrating down. A layer that does not read the number it
  finds is refused.
  """

  @doc "The paths (relative to `context.state_dir`) that `migrate/2` will change, make or remove."
  @callback touches(from :: pos_integer(), context :: map()) :: [String.t()]

  @doc "Change the state from format `from` to the layer's own: `:ok` or `{:error, text}`."
  @callback migrate(from :: pos_integer(), context :: map()) :: :ok | {:error, String.t()}

  @max_files 4_096
  @max_bytes 64 * 1024 * 1024

  @doc "Whether a manifest's `state` is one a layer may declare."
  def declared?(%{"name" => name, "version" => version, "reads" => reads} = state) do
    is_binary(name) and name =~ ~r/\A[a-z][a-z0-9_]{0,31}\z/ and number?(version) and
      is_list(reads) and length(reads) <= 64 and Enum.all?(reads, &number?/1) and
      version in reads and
      (is_nil(state["migrate"]) or
         (is_binary(state["migrate"]) and
            state["migrate"] =~ ~r/\AElixir\.[A-Z][A-Za-z0-9_.]{0,127}\z/))
  end

  def declared?(_), do: false

  defp number?(n), do: is_integer(n) and n in 1..1_000_000

  @doc """
  What a layer whose manifest declares `state` needs of the numbers kept:
  `:nothing`, `{:migrate, name, from, to, module}`, or `{:error, text}`
  when it cannot start from what is there.
  """
  def needs(nil, _numbers), do: :nothing

  def needs(%{"name" => name, "version" => version, "reads" => reads} = state, numbers) do
    at = numbers[name] || 1

    cond do
      at == version ->
        :nothing

      at not in reads ->
        {:error, "its #{name} state is in format #{at}, which it does not read"}

      at > version ->
        # An older layer that says it reads the newer format as it is.
        :nothing

      state["migrate"] == nil ->
        {:error, "it names nothing to change its #{name} state from format #{at} to #{version}"}

      true ->
        {:migrate, name, at, version, state["migrate"]}
    end
  end

  @doc "The numbers, in words for a mothership: `\"thing 3\"`."
  def words(numbers) when map_size(numbers) == 0, do: nil

  def words(numbers),
    do: numbers |> Enum.sort() |> Enum.map_join(", ", fn {name, n} -> "#{name} #{n}" end)

  @doc """
  Copy aside what `module` says it touches, then let it migrate: `:ok` or
  `{:error, text}` (what it had done by then is for `restore/2`). A reason
  is the module's own words or the kind of its failure, never what it was
  working on.
  """
  def migrate(store, name, from, module, %{state_dir: dir} = context) do
    module = String.to_atom(module)

    with {:ok, paths} <- touched(module, from, context),
         :ok <- copy_aside(store, name, dir, paths) do
      case module.migrate(from, context) do
        :ok -> :ok
        {:error, text} when is_binary(text) -> {:error, "its migration failed: #{text}"}
        _ -> {:error, "its migration did not say :ok"}
      end
    end
  rescue
    e -> {:error, "its migration raised #{inspect(e.__struct__)}"}
  catch
    kind, _ -> {:error, "its migration failed (#{kind})"}
  end

  def migrate(_store, _name, _from, _module, _context),
    do: {:error, "this node says no folder for its state"}

  defp touched(module, from, context) do
    paths = module.touches(from, context)

    if is_list(paths) and paths != [] and Enum.all?(paths, &inside?/1),
      do: {:ok, Enum.uniq(paths)},
      else: {:error, "its migration names no files, or files outside its folder"}
  end

  defp inside?(path) do
    is_binary(path) and String.valid?(path) and Path.type(path) == :relative and
      path not in ["", "."] and ".." not in Path.split(path) and
      not String.contains?(path, <<0>>)
  end

  # --- the copy ---

  defp copy_aside(store, name, dir, paths) do
    place = Path.join([store, "snapshot", name])
    File.rm_rf!(place)
    Keel.Store.mkdir_private!(place)

    with {:ok, _left} <-
           paths
           |> Enum.with_index()
           |> Enum.reduce_while({:ok, {@max_files, @max_bytes}}, fn {path, n}, {:ok, left} ->
             case copy(Path.join(dir, path), Path.join(place, "#{n}"), left) do
               {:ok, left} -> {:cont, {:ok, left}}
               error -> {:halt, error}
             end
           end) do
      # The index last: without it there is no copy, and nothing was
      # changed yet.
      index = %{"dir" => dir, "paths" => paths}
      Keel.Store.write_private!(Path.join(place, "index.json"), JSON.encode!(index))
      :ok
    else
      {:error, why} ->
        File.rm_rf!(place)
        {:error, why}
    end
  end

  # What is at `from`, whatever it is, to `to`, within what is `left`. One
  # that is not there leaves nothing at `to`, which is how it is put back.
  defp copy(from, to, {files, bytes}) do
    case File.lstat(from) do
      {:error, :enoent} ->
        {:ok, {files, bytes}}

      {:ok, %File.Stat{size: size}} when files == 0 or size > bytes ->
        {:error, "it would change more state than can be kept a copy of"}

      {:ok, %File.Stat{type: :regular, size: size}} ->
        with :ok <- File.cp(from, to), do: {:ok, {files - 1, bytes - size}}

      {:ok, %File.Stat{type: :symlink}} ->
        with {:ok, target} <- File.read_link(from),
             :ok <- File.ln_s(target, to),
             do: {:ok, {files - 1, bytes}}

      {:ok, %File.Stat{type: :directory, mode: mode}} ->
        with :ok <- File.mkdir(to),
             {:ok, names} <- File.ls(from),
             {:ok, left} <- copy_all(from, to, Enum.sort(names), {files - 1, bytes}),
             :ok <- File.chmod(to, Bitwise.band(mode, 0o7777)),
             do: {:ok, left}

      # A socket or a device is not state.
      {:ok, _} ->
        {:ok, {files - 1, bytes}}

      {:error, reason} ->
        {:error, reason}
    end
    |> case do
      {:error, reason} when is_atom(reason) ->
        {:error, "a copy of its state could not be made (#{reason})"}

      other ->
        other
    end
  end

  defp copy_all(from, to, names, left) do
    Enum.reduce_while(names, {:ok, left}, fn name, {:ok, left} ->
      case copy(Path.join(from, name), Path.join(to, name), left) do
        {:ok, left} -> {:cont, {:ok, left}}
        error -> {:halt, error}
      end
    end)
  end

  @doc """
  Put back every file kept from before a migration, and let the copies go:
  the names of what was put back (`[]` when there was nothing), or
  `{:error, text}`, the copies kept.
  """
  def restore(store) do
    done =
      for index <- Path.wildcard(Path.join([store, "snapshot", "*", "index.json"])) do
        place = Path.dirname(index)
        %{"dir" => dir, "paths" => paths} = index |> File.read!() |> JSON.decode!()

        for {path, n} <- Enum.with_index(paths) do
          File.rm_rf!(Path.join(dir, path))
          File.mkdir_p!(Path.dirname(Path.join(dir, path)))

          {:ok, _} =
            copy(Path.join(place, "#{n}"), Path.join(dir, path), {@max_files, @max_bytes})
        end

        Path.basename(place)
      end

    forget(store)
    done
  rescue
    e -> {:error, "the state from before could not be put back (#{inspect(e.__struct__)})"}
  end

  @doc "Let go of what was kept from before a migration: the stack is good."
  def forget(store) do
    # The indexes first: a copy half removed must not count as one.
    for index <- Path.wildcard(Path.join([store, "snapshot", "*", "index.json"])),
        do: File.rm!(index)

    File.rm_rf!(Path.join(store, "snapshot"))
    :ok
  end
end
