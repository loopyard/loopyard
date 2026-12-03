defmodule Loopyard.Settings do
  @moduledoc """
  The owner's few choices about how Loopyard shows things, kept in one small
  file (`settings.json`) with the rest. Read when a page opens; there is one
  owner, so there is nothing to keep in memory.
  """

  defp file, do: Loopyard.path("settings.json")

  def all do
    with {:ok, text} <- File.read(file()), {:ok, %{} = map} <- Jason.decode(text) do
      map
    else
      _ -> %{}
    end
  end

  def get(key, default \\ nil), do: Map.get(all(), key, default)

  def put(key, value) do
    Loopyard.write_private!(
      file(),
      Jason.encode_to_iodata!(Map.put(all(), key, value), pretty: true)
    )

    :ok
  end
end
