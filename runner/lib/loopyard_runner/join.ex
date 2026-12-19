defmodule LoopyardRunner.Join do
  @moduledoc """
  Joining a server with the one-time code in its join line.

  The runner posts the code to the server, over TLS held to the server's key
  (`Loopyard.Pin`), with this machine's name and the certificate of its own
  key (`LoopyardRunner.MachineKey`). The server takes the key as this
  machine's from then on. Nothing secret goes either way: the code works
  once, for an hour, and the private key stays here.
  """

  @timeout 15_000

  @doc """
  `{:ok, name}`, what the server calls this machine (its own name for a
  machine joining again), or `{:error, text}`.
  """
  def join(url, pin, code, name, certificate) do
    body =
      URI.encode_query(%{"name" => name, "certificate" => Base.encode64(certificate)})

    case LoopyardRunner.Fetch.request(url, pin, "POST", "/machines/join/" <> code, body) do
      {:ok, 200, called} ->
        {:ok, String.trim(called)}

      {:ok, _status, _body} ->
        {:error,
         "The server did not take that join code: it works once, for an hour. " <>
           "Make a new line on the server's Add a machine page."}

      {:error, text} ->
        {:error, text}
    end
  end

  @doc false
  def timeout, do: @timeout
end
