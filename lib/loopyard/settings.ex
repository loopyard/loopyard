defmodule Loopyard.Settings do
  @moduledoc """
  The owner's few choices about how Loopyard shows things, kept in one small
  file (`settings.json`) with the rest. Read when a page opens; there is one
  owner, so there is nothing to keep in memory.
  """

  defp file, do: Loopyard.path("settings.json")

  def all do
    Loopyard.Held.wait()

    case kept() do
      {:ok, map} -> map
      _ -> %{}
    end
  end

  # No file is no choices yet; one that cannot be read now (too many files
  # are open) is not, and must not be written over as if it were.
  defp kept do
    case File.read(file()) do
      {:ok, text} ->
        case Jason.decode(text) do
          {:ok, %{} = map} -> {:ok, map}
          _ -> {:ok, %{}}
        end

      {:error, :enoent} ->
        {:ok, %{}}

      {:error, _} = error ->
        error
    end
  end

  def get(key, default \\ nil), do: Map.get(all(), key, default)

  def put(key, value) do
    alone(fn ->
      Loopyard.Held.wait()
      {:ok, was} = kept()

      Loopyard.write_private!(
        file(),
        Jason.encode_to_iodata!(Map.put(was, key, value), pretty: true)
      )

      :ok
    end)
  end

  @doc """
  Run `fun` while nobody else changes the file: a choice is read, changed
  and written as one, also around a deploy's migrate steps.
  """
  def alone(fun), do: :global.trans({__MODULE__, self()}, fun, [node()])
end
