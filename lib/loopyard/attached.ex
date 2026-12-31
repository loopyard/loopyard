defmodule Loopyard.Attached do
  @moduledoc """
  Files a person chose for their next message to an agent somewhere other
  than the message box (`by` is the person's id, never their name, which
  another person may take later): in the native app's Attach sheet (`AttachLive`), a
  page of its own, which a LiveView upload cannot hand to the message box's
  page. They wait here, one folder per agent and person, until that person
  sends (`take/4`) or takes one back (`drop/3`), and every page of the agent
  hears when the list changes (`{:attached, id}` on the agent's topic).
  """

  defp dir(id, by) do
    key = :sha256 |> :crypto.hash(by || "") |> Base.encode16(case: :lower) |> binary_part(0, 16)
    Loopyard.path(["agents", id, "attaching", key])
  end

  @doc "Keep a copy of the file at `path` for `by`'s next message to `id`."
  def put(id, by, path, name, type) do
    dir = dir(id, by)
    File.mkdir_p!(dir)
    ref = Loopyard.new_id()
    File.cp!(path, Path.join(dir, ref))

    meta = %{
      "name" => name,
      "type" => type,
      "bytes" => File.stat!(path).size,
      "at" => Loopyard.now()
    }

    File.write!(Path.join(dir, ref <> ".json"), Jason.encode!(meta))
    Loopyard.broadcast("agent:" <> id, {:attached, id})
    ref
  end

  @doc "What `by` has waiting for `id`, oldest first."
  def list(id, by) do
    dir = dir(id, by)

    case File.ls(dir) do
      {:ok, names} ->
        for name <- names,
            String.ends_with?(name, ".json"),
            ref = Path.rootname(name),
            File.regular?(Path.join(dir, ref)),
            {:ok, meta} <- [dir |> Path.join(name) |> File.read!() |> Jason.decode()] do
          %{
            ref: ref,
            path: Path.join(dir, ref),
            name: meta["name"],
            type: meta["type"],
            bytes: meta["bytes"],
            at: meta["at"]
          }
        end
        |> Enum.sort_by(& &1.at)

      _ ->
        []
    end
  end

  def previewable?(%{type: type}),
    do: type == "application/pdf" or Loopyard.Artifacts.image?(type)

  # The chat owns its temporary files. Register only a reference for native
  # viewers, so leaving the chat also revokes its previews without a copy.
  def register_preview(id, by, file) do
    ref = "draft-" <> Loopyard.new_id()
    {:ok, _} = Registry.register(__MODULE__.Previews, {id, by, ref}, file)
    ref
  end

  def forget_preview(id, by, ref), do: Registry.unregister(__MODULE__.Previews, {id, by, ref})

  def preview(id, by, "draft-" <> _ = ref) do
    case Registry.lookup(__MODULE__.Previews, {id, by, ref}) do
      [{_, file}] -> file
      [] -> nil
    end
  end

  def preview(id, by, ref), do: Enum.find(list(id, by), &(&1.ref == ref))

  @doc "Take one back."
  def drop(id, by, ref) do
    if ref =~ ~r/\A[a-z0-9]+\z/ do
      dir = dir(id, by)
      File.rm(Path.join(dir, ref))
      File.rm(Path.join(dir, ref <> ".json"))
      Loopyard.broadcast("agent:" <> id, {:attached, id})
    end

    :ok
  end

  @doc """
  Hand over everything waiting, each as `fun.(path, type, name)` makes it
  (`Loopyard.Attachments.fit/3`), and forget them. With `refs`, only those.
  """
  def take(id, by, fun, refs \\ nil) do
    waiting = for file <- list(id, by), refs == nil or file.ref in refs, do: file
    made = Enum.map(waiting, &fun.(&1.path, &1.type, &1.name))
    Enum.each(waiting, &drop(id, by, &1.ref))
    made
  end
end
