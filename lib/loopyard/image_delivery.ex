defmodule Loopyard.ImageDelivery do
  @moduledoc """
  Loopyard's image delivery policy. The artifact route resolves access and
  storage first. Hyperkit handles generic image resizing, disk caching and
  srcset syntax. The viewer needs only ordinary URLs and HTTP file responses.
  """
  use GenServer
  use Loopyard.StateVersion, version: 1, keys: []
  alias Hyperkit.Images, as: Engine

  @widths [160, 320, 480, 640, 960]

  # Two cold resizes at a time. Requests for the same copy queue on the same
  # worker, which checks Hyperkit's cache again before doing any work.
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  @impl true
  def init(_), do: {:ok, nil}

  @impl true
  def handle_call({path, width}, _from, state) do
    {:reply, Engine.sized(path, width), state}
  end

  def variant(path, type, requested) when type in ["image/png", "image/jpeg"] do
    with width when is_integer(width) <- Engine.side(requested, @widths),
         # A nil driver reads existing copies without starting a converter.
         ^path <- Engine.sized(path, width, driver: nil) do
      key = {path, width}
      GenServer.call({:via, PartitionSupervisor, {__MODULE__, key}}, key, :infinity)
    else
      nil -> path
      cached -> cached
    end
  end

  def variant(path, _, _), do: path

  # Never advertise a scaled copy wider than the source. Quick Look takes
  # the widest candidate, so include the unmodified URL for native previews.
  def srcset(url, size, preview?) do
    original = if size, do: elem(size, 0)
    widths = Enum.filter(@widths, &(is_nil(original) or &1 < original))
    copies = Engine.srcset(url, widths)

    cond do
      widths == [] ->
        "#{url} #{original}w"

      preview? or (original && original <= List.last(@widths)) ->
        "#{copies}, #{url} #{original || 4096}w"

      true ->
        copies
    end
  end
end
