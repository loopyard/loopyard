defmodule LoopyardRunner.Peek do
  @moduledoc """
  The end of the file a background command's output is being written to.

  This is the one place a runner reads a file because it was asked to, so it
  reads very little: only a file named `<task>.output` in a folder named
  `tasks` (where Claude Code writes them), only if it is an ordinary file
  owned by the user the runner runs as (never a link to something else), and
  only its last #{div(32_000, 1000)} kB. Anything else is `nil`. What comes
  back is text for a person to look at; nothing here acts on it.
  """

  @limit 32_000
  @name ~r/\A[A-Za-z0-9_-]{1,64}\.output\z/

  @doc "The last part of the file as valid text, or nil if it may not or cannot be read."
  def tail(path) when is_binary(path) do
    with true <- allowed?(path),
         {:ok, %File.Stat{type: :regular, uid: uid, size: size}} <- File.lstat(path),
         true <- uid == own_uid(),
         {:ok, file} <- File.open(path, [:read, :binary]) do
      from = max(size - @limit, 0)

      try do
        case :file.pread(file, from, @limit) do
          {:ok, data} -> data |> whole_lines(from) |> String.replace_invalid("?")
          :eof -> ""
          _ -> nil
        end
      after
        File.close(file)
      end
    else
      _ -> nil
    end
  end

  def tail(_path), do: nil

  @doc "Whether a path has the shape of a task's output file. Says nothing about what is there."
  def allowed?(path) do
    parts = Path.split(path)

    byte_size(path) <= 1024 and Path.type(path) == :absolute and ".." not in parts and
      Path.basename(Path.dirname(path)) == "tasks" and Path.basename(path) =~ @name
  end

  # A read that starts mid-file starts mid-line; drop the broken first line.
  defp whole_lines(data, 0), do: data

  defp whole_lines(data, _from) do
    case :binary.split(data, "\n") do
      [_cut, rest] -> rest
      [only] -> only
    end
  end

  defp own_uid do
    case :persistent_term.get({__MODULE__, :uid}, nil) do
      nil ->
        {out, 0} = System.cmd("id", ["-u"])
        uid = out |> String.trim() |> String.to_integer()
        :persistent_term.put({__MODULE__, :uid}, uid)
        uid

      uid ->
        uid
    end
  end
end
