defmodule LoopyardRunner.MachineKey do
  @moduledoc """
  This machine's own key, which the server knows it by, as the runner knows
  the server by the server's (`Loopyard.Pin`), kept in the runner's folder.
  The link layer owns it (`LoopyardLink.MachineKey`): the runner and the
  link under it are one machine, with one key.
  """

  alias LoopyardLink.MachineKey, as: Key

  @doc "Where the key is kept."
  def file, do: Key.file(LoopyardRunner.state_dir())

  @doc "Whether this machine has a key yet."
  def exists?, do: File.regular?(file())

  @doc """
  The key, made and kept first if there is none: `%{certificate:, key:}`,
  the certificate DER and the private key as `:ssl` takes it
  (`{:ECPrivateKey, der}`).
  """
  def ensure, do: Key.ensure(LoopyardRunner.state_dir())

  @doc "The key as kept, or `:error` when there is none or it cannot be read."
  def read, do: Key.read(LoopyardRunner.state_dir())

  @doc "What `:ssl` shows the server: this machine's certificate and the key it is for."
  defdelegate certs_keys(identity), to: Key

  @doc "The pin the server knows this machine by."
  defdelegate pin(identity), to: Key
end
