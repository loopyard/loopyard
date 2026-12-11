defmodule Relay.Protocol do
  @moduledoc """
  What a server and a relay agree on before either says anything: what a
  name looks like, and the words a server signs to claim one.
  """

  @context "loopyard-relay-v1"

  @doc "The message a server signs to claim a name: the relay's challenge bound to the name."
  def claim(nonce, name), do: @context <> "\n" <> Base.encode64(nonce) <> "\n" <> name

  @doc "Whether `text` can be a server's name: a DNS label."
  def label?(text), do: is_binary(text) and text =~ ~r/\A[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\z/

  @doc """
  The name a browser asks for to reach one of a server's forwarded ports:
  the port, a hyphen, the server's name. One label, so the certificate for
  a relay's names covers it.
  """
  def port_label(port, name) when is_integer(port), do: "#{port}-#{name}"

  @doc "A port's label taken apart: `{port, name}`, or nil when `label` is not one."
  def port_of(label) do
    with [_, digits, name] <- Regex.run(~r/\A([1-9][0-9]{1,4})-(.+)\z/, label),
         port when port <= 65_535 <- String.to_integer(digits),
         true <- label?(name) do
      {port, name}
    else
      _ -> nil
    end
  end
end
