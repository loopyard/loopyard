defmodule Loopyard do
  @moduledoc """
  Loopyard 2: one place to run Claude Code agents on several accounts and
  machines. See docs/loopyard-v2.md.

  This module holds the few things everything else needs: where state lives,
  how ids are made, and the one pub/sub.
  """

  @doc "The directory that holds everything Loopyard owns."
  def home, do: Application.fetch_env!(:loopyard, :home)

  @doc """
  What this Loopyard is called wherever a person reads it: Home and the
  column, every page of getting in, a machine's request and Terminal on
  it, and the app's list of servers (`LoopyardWeb.Pass`). It is the name
  of the computer it runs on (`Loopyard.Machines.local/0`), unless it was
  given one of its own (`loopyard_name` in the settings). One name, from
  here only: two read as two Loopyards.
  """
  def name do
    case Loopyard.Settings.get("loopyard_name") do
      name when is_binary(name) and name != "" -> name
      _ -> Loopyard.Machines.local().name
    end
  end

  @doc "A path under `home/0`."
  def path(parts), do: Path.join([home() | List.wrap(parts)])

  @doc "A new short id: lowercase letters and digits, safe in paths and URLs."
  def new_id, do: 6 |> :crypto.strong_rand_bytes() |> Base.encode32(case: :lower, padding: false)

  @doc "Whether `id` has the shape of an id made by `new_id/0` (so it is safe in a path)."
  def id?(id), do: is_binary(id) and Regex.match?(~r/\A[a-z0-9][a-z0-9_-]{0,40}\z/, id)

  @doc "Now, in milliseconds since the epoch."
  def now, do: System.system_time(:millisecond)

  def subscribe(topic), do: Phoenix.PubSub.subscribe(Loopyard.PubSub, topic)
  def unsubscribe(topic), do: Phoenix.PubSub.unsubscribe(Loopyard.PubSub, topic)
  def broadcast(topic, message), do: Phoenix.PubSub.broadcast(Loopyard.PubSub, topic, message)

  @doc "Write a file so that a reader never sees half of it, readable by the owner only."
  def write_private!(path, data) do
    # Not while a deploy's migrate steps change the home's files.
    Loopyard.Held.wait()
    File.mkdir_p!(Path.dirname(path))
    tmp = path <> ".tmp-" <> new_id()
    # The owner's alone before anything is in it.
    File.touch!(tmp)
    File.chmod!(tmp, 0o600)
    File.write!(tmp, data)
    File.rename!(tmp, path)
  end
end
