defmodule LoopyardRunner.RelayAt do
  @moduledoc """
  Where this machine's server is reached through the relay, kept in the
  runner's folder (`relay`, `"host:port"`): the way it falls back to when it
  cannot reach the server directly (`LoopyardRunner.Link`).

  The join line gives it when the server has remote access on (`--relay`),
  and the server says it again each time the runner attaches and whenever
  it changes (`{:relay_at, address}`), so a runner that joined before is
  told by itself. Whatever answers there is held to the server's key like
  any other address, so the address is not a secret, nor anything to trust.
  """

  @doc "The kept address as `{host, port}`, or nil."
  def kept do
    with {:ok, text} <- File.read(file()),
         {:ok, address} <- LoopyardRunner.CLI.address(String.trim(text)) do
      address
    else
      _ -> nil
    end
  end

  @doc "Keep `address` (`\"host:port\"`), or forget it (nil)."
  def keep(nil) do
    File.rm(file())
    :ok
  end

  def keep(address) when is_binary(address) do
    File.mkdir_p!(Path.dirname(file()))
    File.write!(file(), address)
    :ok
  end

  @doc "`{host, port}` as the file holds it."
  def text({host, port}),
    do: if(String.contains?(host, ":"), do: "[#{host}]:#{port}", else: "#{host}:#{port}")

  defp file, do: Path.join(LoopyardRunner.state_dir(), "relay")
end
