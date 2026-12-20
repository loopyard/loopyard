defmodule LoopyardKernel.Transfer do
  @moduledoc """
  Fetching a bundle a part at a time (`LoopyardKernel.Contract`).

  The kernel asks for the next part only when it has the last, so it never
  holds more than one in flight. Parts are appended to a file named by the
  bundle's hash, so a fetch cut off by a dropped link goes on from the last
  whole part when the same bundle is offered again. A part is only bytes:
  the hash over the whole is the check (`LoopyardKernel.Store.install/2`).
  """

  import LoopyardKernel.Contract, only: [part_bytes: 0]

  @doc """
  Fetch bundle `hash` of `size` bytes into `file`. `ask` is a function
  `n -> {:ok, {:part, n, bytes}} | other`, `told` is called with
  `{have, of}` after each part (and once at the start). `:ok` when every
  part is on disk, or `{:error, text}` with the whole parts kept.
  """
  def fetch(ask, size, file, told \\ fn _ -> :ok end) do
    of = div(size + part_bytes() - 1, part_bytes())
    LoopyardKernel.Store.mkdir_private!(Path.dirname(file))
    have = min(div(file_size(file), part_bytes()), of)
    {:ok, io} = File.open(file, [:read, :write, :binary])
    File.chmod!(file, 0o600)

    try do
      # Whatever follows the last whole part is cut off: it may be half a part.
      {:ok, _} = :file.position(io, have * part_bytes())
      :ok = :file.truncate(io)
      told.({have, of})

      Enum.reduce_while(have..(of - 1)//1, :ok, fn n, :ok ->
        want = min(part_bytes(), size - n * part_bytes())

        case ask.(n) do
          {:ok, {:part, ^n, bin}} when byte_size(bin) == want ->
            :ok = IO.binwrite(io, bin)
            told.({n + 1, of})
            {:cont, :ok}

          {:ok, {:part, _, _}} ->
            {:halt, {:error, "part #{n + 1} of #{of} was not the part asked for"}}

          other ->
            {:halt, {:error, "part #{n + 1} of #{of} did not come: #{inspect(other, limit: 4)}"}}
        end
      end)
    after
      File.close(io)
    end
  end

  defp file_size(file) do
    case File.stat(file) do
      {:ok, %{size: size}} -> size
      _ -> 0
    end
  end
end
