defmodule LoopyardWeb.ArrivingController do
  @moduledoc """
  A file on its way up, a piece at a time (`Loopyard.Arriving`): `show` says
  how much is here, `update` takes the bytes from `at` on. Every byte that
  came is kept, also of a piece that was cut short.
  """
  use LoopyardWeb, :controller

  alias Loopyard.Arriving

  def show(conn, params) do
    with_file(conn, params, fn _path, have -> json(conn, %{have: have}) end)
  end

  def update(conn, %{"at" => at} = params) do
    with_file(conn, params, fn path, have ->
      if at == Integer.to_string(have) do
        Arriving.claim(path)

        # What the request before this one had still to write is counted.
        try do
          if Arriving.size(path) == have,
            do: take(conn, path, have),
            else: answer(conn, 409, Arriving.size(path))
        after
          Arriving.release(path)
        end
      else
        answer(conn, 409, have)
      end
    end)
  end

  defp with_file(conn, %{"id" => id, "key" => key}, fun) do
    with true <- Loopyard.id?(id) and Arriving.key?(key),
         %{archived: false} <- Loopyard.Agents.get(id),
         [print] when byte_size(print) in 1..100 <- get_req_header(conn, "x-file-print") do
      by = conn.assigns.person.id
      fun.(Arriving.path(id, by, key), Arriving.have(id, by, key, print))
    else
      _ -> send_resp(conn, 404, "Not found")
    end
  end

  defp take(conn, path, have) do
    file = File.open!(path, [:append, :raw, :binary])

    try do
      write(conn, file, have)
    after
      File.close(file)
    end
  end

  defp write(conn, file, have) do
    case read_body(conn, length: 64_000, read_length: 64_000, read_timeout: 20_000) do
      {more, data, conn} when more in [:ok, :more] ->
        have = have + byte_size(data)

        cond do
          have > Arriving.max() ->
            answer(conn, 413, have - byte_size(data))

          more == :more ->
            :ok = :file.write(file, data)
            write(conn, file, have)

          true ->
            :ok = :file.write(file, data)
            answer(conn, 200, have)
        end

      {:error, _} ->
        conn |> put_resp_header("connection", "close") |> answer(408, have)
    end
  rescue
    # The link went part way through; what came is kept.
    Bandit.HTTPError -> conn |> put_resp_header("connection", "close") |> answer(408, have)
    Bandit.TransportError -> conn |> put_resp_header("connection", "close") |> answer(408, have)
  end

  defp answer(conn, status, have), do: conn |> put_status(status) |> json(%{have: have})
end
