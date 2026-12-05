defmodule LoopyardRunner.Roots do
  @moduledoc """
  The folders a runner may start processes in, given with `--path` when it is
  started (`/` for the whole machine).

  This limits where a process is STARTED, nothing more. It is not a sandbox:
  Claude Code started in an allowed folder can still read and run things
  elsewhere on the machine, subject to its own permission prompts. It keeps an
  agent from being pointed at a folder the owner did not offer.

  Paths are compared as real paths, with `..` and symbolic links followed the
  way the system follows them, so neither can step outside. A folder that does
  not exist yet (the runner makes it) is judged by its nearest existing parent.
  """

  @doc """
  The folders as given on a command line, made absolute (`~` is the home
  folder) and real. Each must exist and be a folder.
  """
  @spec parse([String.t()]) :: {:ok, [String.t()]} | {:error, String.t()}
  def parse(paths) when is_list(paths) do
    Enum.reduce_while(paths, {:ok, []}, fn given, {:ok, found} ->
      full = Path.expand(given)

      case File.stat(full) do
        {:ok, %File.Stat{type: :directory}} ->
          {:cont, {:ok, [real(full) | found]}}

        {:ok, _} ->
          {:halt, {:error, "--path #{given} is not a folder."}}

        {:error, _} ->
          {:halt, {:error, "--path #{given}: there is no such folder."}}
      end
    end)
    |> case do
      {:ok, found} -> {:ok, found |> Enum.reverse() |> Enum.uniq()}
      error -> error
    end
  end

  @doc """
  Whether a process may be started in `cwd`. `nil` roots mean nothing was
  said about them (a runner used as a library, as in tests): no limit.
  """
  @spec check([String.t()] | nil, String.t()) :: :ok | {:error, String.t()}
  def check(nil, _cwd), do: :ok

  def check(roots, cwd) when is_list(roots) and is_binary(cwd) do
    cond do
      Path.type(cwd) != :absolute ->
        {:error, "#{cwd} is not a full path, so it cannot be checked against " <> said(roots)}

      Enum.any?(roots, &within?(real(cwd), &1)) ->
        :ok

      true ->
        {:error, "#{cwd} is outside " <> said(roots)}
    end
  end

  defp said(roots),
    do:
      "the folders this runner may start agents in: #{Enum.join(roots, ", ")}. " <>
        "Start the runner again with another --path to allow it."

  @doc """
  Whether `path` is `root` or inside it. Both are taken as written: absolute
  and already resolved.
  """
  @spec within?(String.t(), String.t()) :: boolean()
  def within?(_path, "/"), do: true

  def within?(path, root) do
    root = String.trim_trailing(root, "/")
    path == root or String.starts_with?(path, root <> "/")
  end

  @doc """
  The real path of an absolute `path`: every symbolic link followed and every
  `..` taken as the system takes it (the parent of where the path has got to,
  links followed). Once a part does not exist, what follows is taken as
  written, since the runner would make those folders itself.
  """
  @spec real(String.t()) :: String.t()
  def real(path), do: walk(Path.split(path), "/", 0)

  # Far more links than any real path follows; past it, a loop.
  @max_links 40

  defp walk([], at, _links), do: at
  defp walk(["/" | rest], _at, links), do: walk(rest, "/", links)
  defp walk(["." | rest], at, links), do: walk(rest, at, links)
  defp walk([".." | rest], at, links), do: walk(rest, Path.dirname(at), links)

  defp walk([name | rest], at, links) do
    next = Path.join(at, name)

    case :file.read_link_all(String.to_charlist(next)) do
      # An absolute target starts again from the top (its split begins with
      # "/"); a relative one is followed from the folder the link sits in.
      {:ok, target} when links < @max_links ->
        walk(Path.split(to_string(target)) ++ rest, at, links + 1)

      _ ->
        if File.exists?(next),
          do: walk(rest, next, links),
          else: lexical(rest, next)
    end
  end

  defp lexical([], at), do: at
  defp lexical(["." | rest], at), do: lexical(rest, at)
  defp lexical([".." | rest], at), do: lexical(rest, Path.dirname(at))
  defp lexical([name | rest], at), do: lexical(rest, Path.join(at, name))
end
