defmodule LoopyardRunner.Enclosures do
  @moduledoc """
  Files an agent passes on with a message to another agent (`send_message`
  with `attachments`), read here by its own MCP helper and sent up as bytes,
  so they reach a recipient on any machine.

  Only files the agent can already read without asking are taken: under its
  working folder (the folder its harness started this helper in), the
  folder of files the person attached to its messages
  (`LoopyardRunner.Files`), or its `attach_file` staging folder. Each path
  is resolved through its links first, and what is read is the resolved
  file, so a link cannot lead outside. A hidden name under one of those
  folders (`.env`, `.git/`, `.ssh/`) is never taken: the agent copies a file
  it really means into the staging folder, through its own tools.
  """

  @most 10
  @max 30_000_000
  @total 60_000_000

  @doc "Most files one message carries."
  def most, do: @most

  @doc "Largest file, in bytes."
  def max, do: @max

  @doc "Largest total, in bytes: base64 of it stays inside one link frame."
  def total, do: @total

  @doc """
  The folders an agent's files may come from: the staging folder (if made),
  its files folder under the runner's `home`, and the working folder `cwd`
  unless that is the whole disk or the home folder itself.
  """
  def roots(home, proc, outbox, cwd \\ File.cwd()) do
    staged = with {:ok, dir} <- outbox, do: dir, else: (_ -> nil)

    files =
      case String.split(proc || "", ".") do
        [id | _] when id != "" -> Path.join([Path.expand(home), "files", id])
        _ -> nil
      end

    working =
      with {:ok, dir} <- cwd,
           true <- dir not in ["/", System.user_home()] do
        dir
      else
        _ -> nil
      end

    for root <- [working, files, staged],
        is_binary(root),
        {:ok, real} <- [realpath(root)],
        real != "/",
        uniq: true,
        do: real
  end

  @doc """
  Read `paths` for a message: `{:ok, [%{"name" => name, "data" => base64}]}`,
  or `{:error, words for the agent}` naming the first one refused.
  """
  def read(paths, roots) when is_list(paths) do
    cond do
      paths == [] ->
        {:ok, []}

      length(paths) > @most ->
        {:error, "Attach at most #{@most} files to one message."}

      not Enum.all?(paths, &is_binary/1) ->
        {:error, "attachments is a list of absolute file paths."}

      true ->
        paths
        |> Enum.uniq()
        |> Enum.reduce_while({:ok, [], 0}, fn path, {:ok, files, sum} ->
          case one(path, roots) do
            {:ok, _file, size} when sum + size > @total ->
              {:halt, {:error, "The attachments come to more than 60 MB together. Send fewer."}}

            {:ok, file, size} ->
              {:cont, {:ok, [file | files], sum + size}}

            {:error, why} ->
              {:halt, {:error, why}}
          end
        end)
        |> case do
          {:ok, files, _sum} -> {:ok, Enum.reverse(files)}
          error -> error
        end
    end
  end

  def read(_paths, _roots), do: {:error, "attachments is a list of absolute file paths."}

  defp one(path, roots) do
    shown = inspect(path)

    with {:absolute, true} <- {:absolute, absolute?(path)},
         {:found, {:ok, real}} <- {:found, realpath(path)},
         {:inside, true} <- {:inside, inside?(real, roots)},
         {:file, {:ok, %{type: :regular, size: size}}} when size > 0 <- {:file, File.stat(real)},
         {:size, true} <- {:size, size <= @max},
         name = Path.basename(real),
         {:name, true} <- {:name, LoopyardRunner.Outbox.valid?(name)},
         {:read, {:ok, bytes}} when byte_size(bytes) == size <- {:read, read_file(real, size)} do
      {:ok, %{"name" => name, "data" => Base.encode64(bytes)}, size}
    else
      {:absolute, _} ->
        {:error, "#{shown} is not an absolute path. Give each file's full path."}

      {:found, _} ->
        {:error, "#{shown} was not found."}

      {:inside, _} ->
        {:error,
         "#{shown} is outside the folders you can pass files from: your working folder, " <>
           "the folder of files the person sent you, and attach_file's staging folder " <>
           "(hidden names are never taken). Copy the file into the staging folder first " <>
           "if it is meant to go."}

      {:file, _} ->
        {:error, "#{shown} is not a file with something in it."}

      {:size, _} ->
        {:error, "#{shown} is larger than 30 MB."}

      {:name, _} ->
        {:error, "#{shown} has a name that cannot be passed on. Copy it under a plain name."}

      {:read, _} ->
        {:error, "#{shown} could not be read."}
    end
  end

  defp absolute?(path),
    do: String.valid?(path) and not String.contains?(path, <<0>>) and Path.type(path) == :absolute

  defp read_file(path, size), do: File.open(path, [:read, :binary], &IO.binread(&1, size + 1))

  # Under a root, with no hidden name between the root and the file.
  defp inside?(real, roots) do
    Enum.any?(roots, fn root ->
      case Path.relative_to(real, root) do
        ^real ->
          false

        rel ->
          parts = Path.split(rel)
          parts != [] and not Enum.any?(parts, &String.starts_with?(&1, "."))
      end
    end)
  end

  @doc "A path with every link followed, as the file system resolves it, or `:error`."
  def realpath(path) do
    case Path.split(Path.expand(path)) do
      ["/" | parts] -> resolve(parts, "/", 0)
      _ -> :error
    end
  end

  defp resolve(_parts, _at, links) when links > 40, do: :error
  defp resolve([], at, _links), do: {:ok, at}

  defp resolve([part | rest], at, links) do
    next = Path.join(at, part)

    case File.read_link(next) do
      {:ok, target} ->
        case Path.split(Path.expand(target, at)) do
          ["/" | parts] -> resolve(parts ++ rest, "/", links + 1)
          _ -> :error
        end

      {:error, :einval} ->
        resolve(rest, next, links)

      {:error, _} ->
        :error
    end
  end
end
