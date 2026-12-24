defmodule LoopyardRunner.LinkAt do
  @moduledoc """
  Where this machine's server has said its machine link is, kept in the
  runner's folder (`links`, one `"host:port"` a line): every address it
  can be reached at directly, the one that last worked first
  (`LoopyardRunner.Link`).

  The command gives one (`--link`, the server's address when the machine
  joined); the server says all of its own as the runner attaches and
  whenever they change (`{:link_at, addresses}`), so a machine whose server
  moved to another address, or has two, finds it again by itself. Like the
  relay's address (`LoopyardRunner.RelayAt`), each is only a hint: what
  answers there is held to the server's key before anything is said, so a
  wrong one costs a few seconds and learns nothing.
  """

  # The most addresses kept from the server's list, besides the one that
  # last worked: a machine has a few (Wi-Fi, a cable, Tailscale); each one
  # that does not answer costs a few seconds before the next is tried.
  @most 6

  @doc "How many of the server's addresses are kept."
  def most, do: @most

  @doc "The kept addresses as `{host, port}`, the one that last worked first."
  def kept do
    case File.read(file()) do
      {:ok, text} when byte_size(text) < 4_096 -> parse(String.split(text, "\n", trim: true))
      _ -> []
    end
  end

  @doc """
  Keep `addresses` (`{host, port}`, in order), or forget them all (`[]`).
  At most `most/0` plus one are kept.
  """
  def keep([]) do
    File.rm(file())
    :ok
  end

  def keep(addresses) when is_list(addresses) do
    text = addresses |> Enum.take(@most + 1) |> Enum.map_join(&(text(&1) <> "\n"))

    if File.read(file()) != {:ok, text} do
      File.mkdir_p!(Path.dirname(file()))
      tmp = file() <> ".tmp"
      File.write!(tmp, text)
      File.rename!(tmp, file())
    end

    :ok
  end

  @doc """
  What the server said (`["host:port", ...]`) as `{host, port}`, in its
  order, without what cannot be read or is said twice, at most `most/0`.
  """
  def parse(texts) when is_list(texts) do
    texts
    |> Enum.flat_map(fn text ->
      case is_binary(text) && LoopyardRunner.CLI.address(String.trim(text)) do
        {:ok, address} -> [address]
        _ -> []
      end
    end)
    |> Enum.uniq()
    |> Enum.take(@most + 1)
  end

  defdelegate text(address), to: LoopyardRunner.RelayAt

  defp file, do: Path.join(LoopyardRunner.state_dir(), "links")
end
