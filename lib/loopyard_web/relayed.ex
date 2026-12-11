defmodule LoopyardWeb.Relayed do
  @moduledoc """
  The door requests from the relay come in by. `Loopyard.Remote` gives the
  relay a listener of its own on this machine, and this is what that
  listener serves: the endpoint, with each request marked as having come
  that way.

  The mark is a header carrying a value made when the server starts and
  known to nothing outside it, so a request at any other door cannot wear
  it, whatever it says about itself. What a request names as its host, and
  whether the relay is attached at that moment, do not come into it.
  """
  @behaviour Plug

  @header "x-loopyard-relayed"

  @impl true
  def init(opts), do: LoopyardWeb.Endpoint.init(opts)

  @impl true
  def call(conn, opts),
    do: conn |> mark() |> LoopyardWeb.Endpoint.call(opts)

  @doc "Mark a request as having come through the relay (the listener does; a test may)."
  def mark(conn), do: Plug.Conn.put_req_header(conn, @header, token())

  @doc "Whether these headers (`[{name, value}]`) carry the mark."
  def marked?(headers) when is_list(headers) do
    Enum.any?(headers, fn
      {@header, value} -> Plug.Crypto.secure_compare(value, token())
      _ -> false
    end)
  end

  def marked?(_), do: false

  defp token do
    case :persistent_term.get(__MODULE__, nil) do
      nil ->
        token = 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)
        :persistent_term.put(__MODULE__, token)
        :persistent_term.get(__MODULE__)

      token ->
        token
    end
  end
end
