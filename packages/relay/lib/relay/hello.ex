defmodule Relay.Hello do
  @moduledoc """
  What a visitor's TLS hello asks for by name (ALPN), read without
  answering it. The hello is the one part of TLS sent in the clear, so a
  server can choose which of its listeners a sealed visitor goes to before
  any of them has said a word; the visitor's TLS then runs with that
  listener, end to end, as if it had dialled it.

  Only the first record is read: a ClientHello fits in one (16 KB), and
  one that does not is taken as asking for nothing.
  """

  @record 16_384 + 5

  @doc """
  Read the first TLS record from `recv` (a function `timeout -> {:ok,
  binary} | {:error, _}`) within `timeout` ms. `{:ok, bytes}`: everything
  read, to be passed on as it came, which may run past the record.
  """
  def read(recv, timeout) do
    deadline = System.monotonic_time(:millisecond) + timeout
    more(recv, "", deadline)
  end

  defp more(recv, so_far, deadline) do
    left = deadline - System.monotonic_time(:millisecond)

    cond do
      whole?(so_far) or byte_size(so_far) >= @record -> {:ok, so_far}
      left <= 0 -> {:error, :timeout}
      true -> with {:ok, data} <- recv.(left), do: more(recv, so_far <> data, deadline)
    end
  end

  defp whole?(<<_type, _version::16, length::16, rest::binary>>), do: byte_size(rest) >= length
  defp whole?(_), do: false

  @doc """
  The protocols a ClientHello offers by ALPN, in its order: `[]` when it
  offers none, or the bytes are not a ClientHello.
  """
  def alpn(<<22, _version::16, length::16, record::binary-size(length), _::binary>>),
    do: client_hello(record)

  def alpn(_), do: []

  defp client_hello(
         <<1, _length::24, _client_version::16, _random::binary-32, session::8,
           _session::binary-size(session), ciphers::16, _ciphers::binary-size(ciphers),
           compression::8, _compression::binary-size(compression), length::16,
           extensions::binary-size(length), _::binary>>
       ),
       do: extensions(extensions)

  defp client_hello(_), do: []

  # ALPN is extension 16: a list of names, each its length and its bytes.
  defp extensions(<<16::16, length::16, data::binary-size(length), _::binary>>) do
    case data do
      <<list::16, names::binary-size(list)>> -> names(names, [])
      _ -> []
    end
  end

  defp extensions(<<_type::16, length::16, _::binary-size(length), rest::binary>>),
    do: extensions(rest)

  defp extensions(_), do: []

  defp names(<<>>, acc), do: Enum.reverse(acc)

  defp names(<<length::8, name::binary-size(length), rest::binary>>, acc) when length > 0,
    do: names(rest, [name | acc])

  defp names(_, _acc), do: []
end
