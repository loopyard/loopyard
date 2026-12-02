defmodule Loopyard.Folders do
  @moduledoc """
  Folder suggestions for the machine Loopyard runs on, so a path does not have
  to be typed out on a phone. Only names of directories are returned, never
  file contents, and only to the owner's own pages.
  """

  @limit 14

  @doc """
  Directories that continue what has been typed so far, written with `~`.
  The ones changed most recently come first: in a home folder those are the
  ones being worked in, and an alphabetical list cut short never reaches them.
  """
  def suggest(typed) when is_binary(typed) do
    home = System.user_home() || "/"
    typed = if String.trim(typed) == "", do: "~/", else: String.trim(typed)
    full = Loopyard.Claude.expand(typed, home)

    {dir, prefix} =
      if String.ends_with?(full, "/") or File.dir?(full),
        do: {full, ""},
        else: {Path.dirname(full), Path.basename(full)}

    case File.ls(dir) do
      {:ok, names} ->
        names
        |> Enum.filter(
          &(not String.starts_with?(&1, ".") and
              String.starts_with?(String.downcase(&1), String.downcase(prefix)))
        )
        |> Enum.map(&Path.join(dir, &1))
        |> Enum.flat_map(fn path ->
          case File.stat(path, time: :posix) do
            {:ok, %File.Stat{type: :directory, mtime: mtime}} -> [{path, mtime}]
            _ -> []
          end
        end)
        |> Enum.sort_by(fn {path, mtime} -> {-mtime, String.downcase(path)} end)
        |> Enum.take(@limit)
        |> Enum.map(fn {path, _mtime} -> tilde(path, home) end)

      _ ->
        []
    end
  end

  defp tilde(path, home) do
    if String.starts_with?(path, home <> "/"),
      do: "~" <> String.trim_leading(path, home),
      else: path
  end
end
