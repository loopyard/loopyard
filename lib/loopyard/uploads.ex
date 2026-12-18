defmodule Loopyard.Uploads do
  @moduledoc """
  The files a person attached to an agent's messages, as files on the
  agent's machine.

  A file in a message is read by Claude once, in that turn. To use it later
  (put a photo on a site, read a CSV again) Claude needs it as a file, so
  the runner keeps each one under its own name in a folder for that agent
  (`LoopyardRunner.Files`), and the message says where. The folder is the
  runner's "files" fact plus the agent's id; a runner that does not say it
  keeps none, and nothing here is done for its agents.

  What was kept is listed in `agents/<id>/uploads.json`, written only by
  the agent's own process: name, size, kind, when, and the hash of a
  picture or PDF, by which the page can show it.
  """

  alias Loopyard.Machines

  @mark "[Loopyard saved the attached files on this machine:"

  @doc "The folder on the agent's machine, or nil when its runner keeps no files."
  def dir(%{id: id, machine_id: machine_id}) do
    case Machines.facts(machine_id)["files"] do
      base when is_binary(base) and base != "" -> Path.join(base, id)
      _ -> nil
    end
  end

  @doc "What was kept for an agent, newest first."
  def list(agent_id) do
    with true <- Loopyard.id?(agent_id),
         {:ok, json} <- File.read(index(agent_id)),
         {:ok, rows} when is_list(rows) <- Jason.decode(json) do
      Enum.sort_by(rows, & &1["at"], :desc)
    else
      _ -> []
    end
  end

  @doc "Bytes kept for an agent."
  def bytes(agent_id), do: agent_id |> list() |> Enum.map(&(&1["bytes"] || 0)) |> Enum.sum()

  @doc """
  Give each of a message's files (as `Loopyard.Attachments.fit/3` made them)
  a name of its own in the agent's folder and list it. Returns the paths, in
  the same order, for `Loopyard.Inference.Protocol.user/3`.
  """
  def keep(_agent_id, nil, _files), do: []
  def keep(_agent_id, _dir, []), do: []

  def keep(agent_id, dir, files) do
    {rows, names} =
      Enum.reduce(files, {list(agent_id), []}, fn file, {rows, names} ->
        bytes = bytes_of(file)
        sha = :sha256 |> :crypto.hash(bytes) |> Base.encode16(case: :lower)
        name = free(named(file), sha, rows)

        row = %{
          "name" => name,
          "sha" => sha,
          "bytes" => byte_size(bytes),
          "type" => file[:media_type],
          "at" => Loopyard.now()
        }

        # A file that is in no message is kept here too, so it can be sent
        # to the machine again (`carried/2`).
        if is_map_key(file, :file), do: store(agent_id, name, bytes)

        {[row | Enum.reject(rows, &(&1["name"] == name))], [name | names]}
      end)

    write(agent_id, rows)
    names |> Enum.reverse() |> Enum.map(&Path.join(dir, &1))
  end

  @doc "Take a file off the list. The runner is told by the caller."
  def forget(agent_id, name) do
    File.rm(stored(agent_id, name))
    write(agent_id, Enum.reject(list(agent_id), &(&1["name"] == name)))
  end

  @doc "The lines after a message's files that say where they were kept."
  def note([]), do: []

  def note(paths),
    do: [%{"type" => "text", "text" => Enum.join([@mark | paths], "\n") <> "]"}]

  @doc "Whether a piece of text is such a note."
  def note?(text), do: String.starts_with?(text, @mark)

  @doc """
  The files a message carries with the names they were kept under, as
  `{name, bytes}`, read back from the message itself (its pictures and PDFs
  put back inline). A note names the files just before it, in order; a
  file from before notes were written has no name and is left out. Names
  past those files are of files only saved, read back from this agent's
  copy of them.
  """
  def carried(message, agent_id \\ nil)

  def carried(%{"message" => %{"content" => content}}, agent_id) when is_list(content) do
    {found, _run} =
      Enum.reduce(content, {[], []}, fn
        %{"type" => "text", "text" => text}, {found, run} ->
          if note?(text),
            do: {found ++ pair(Enum.reverse(run), text, agent_id), []},
            else: {found, []}

        %{"type" => kind} = block, {found, run} when kind in ["image", "document"] ->
          {found, [block | run]}

        _other, acc ->
          acc
      end)

    found
  end

  def carried(_message, _agent_id), do: []

  defp pair(blocks, text, agent_id) do
    names =
      text
      |> String.trim_trailing("]")
      |> String.split("\n")
      |> tl()
      |> Enum.map(&Path.basename/1)

    inline =
      for {block, name} <- Enum.zip(blocks, names), bytes = block_bytes(block), do: {name, bytes}

    only_saved =
      for name <- Enum.drop(names, length(blocks)),
          agent_id != nil,
          {:ok, bytes} <- [File.read(stored(agent_id, name))],
          do: {name, bytes}

    inline ++ only_saved
  end

  defp store(agent_id, name, bytes) do
    path = stored(agent_id, name)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, bytes)
  end

  defp stored(agent_id, name),
    do: Loopyard.path(["agents", agent_id, "files", Path.basename(name)])

  defp block_bytes(%{"source" => %{"type" => "base64", "data" => data}}) do
    case Base.decode64(data, ignore: :whitespace) do
      {:ok, bytes} -> bytes
      :error -> nil
    end
  end

  defp block_bytes(%{"source" => %{"type" => "text", "data" => text}}), do: text
  defp block_bytes(_), do: nil

  defp bytes_of(%{file: bytes}), do: bytes
  defp bytes_of(%{text: text}), do: text
  defp bytes_of(%{data: data}), do: Base.decode64!(data)

  @extensions %{
    "image/png" => ".png",
    "image/jpeg" => ".jpg",
    "image/gif" => ".gif",
    "image/webp" => ".webp",
    "application/pdf" => ".pdf"
  }

  # The name the person's file had, made safe for a folder, with the ending
  # of what it is now: a HEIC photo was sent as a JPEG.
  defp named(file) do
    name =
      (file[:name] || "")
      |> Path.basename()
      |> String.replace(~r/[\x00-\x1f\/\\:]/u, "_")
      |> String.trim_leading(".")
      |> String.trim()

    name = if name == "", do: "file", else: name
    ending = @extensions[file[:media_type]]
    kept = String.downcase(Path.extname(name))

    cond do
      ending == nil -> name
      kept == ending or (ending == ".jpg" and kept == ".jpeg") -> name
      true -> Path.rootname(name) <> ending
    end
    |> shorten()
  end

  defp shorten(name) when byte_size(name) <= 120, do: name

  defp shorten(name),
    do: String.slice(Path.rootname(name), 0, 60) <> Path.extname(name)

  # Another file already has the name: this one says which it is by its hash.
  defp free(name, sha, rows) do
    case Enum.find(rows, &(&1["name"] == name)) do
      nil -> name
      %{"sha" => ^sha} -> name
      _ -> Path.rootname(name) <> "-" <> String.slice(sha, 0, 8) <> Path.extname(name)
    end
  end

  defp write(agent_id, rows) do
    path = index(agent_id)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, Jason.encode!(rows))
  end

  defp index(agent_id), do: Loopyard.path(["agents", agent_id, "uploads.json"])
end
