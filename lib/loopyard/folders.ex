defmodule Loopyard.Folders do
  @moduledoc """
  Folder suggestions for the machine Loopyard runs on, so a path does not have
  to be typed out on a phone. Only names of directories are returned, never
  file contents, and only to the owner's own pages.
  """

  @limit 14

  @doc "Directories that continue what has been typed so far, written with `~`."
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
        |> Enum.sort_by(&String.downcase/1)
        |> Enum.map(&Path.join(dir, &1))
        |> Enum.filter(&File.dir?/1)
        |> Enum.take(@limit)
        |> Enum.map(&tilde(&1, home))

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
