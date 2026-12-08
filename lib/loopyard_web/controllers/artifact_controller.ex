defmodule LoopyardWeb.ArtifactController do
  @moduledoc """
  Serves an image that rode in an agent's stream. A file is addressed only by
  agent and content hash; nothing in the request can name a path.
  """
  use LoopyardWeb, :controller

  def show(conn, %{"id" => id, "sha" => sha}), do: image(conn, id, sha)

  # The same image for someone following with a watch link: the token says
  # which agent, and only that agent's images are looked up.
  def watch(conn, %{"token" => token, "sha" => sha}) do
    case Loopyard.Agents.watched(token) do
      %{id: id} -> image(conn, id, sha)
      nil -> send_resp(conn, 404, "Not found")
    end
  end

  defp side(s) when is_binary(s) do
    case Integer.parse(s) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp side(_), do: nil

  # What the file is called once it is saved or shared: short, and with the
  # ending its kind has, so whatever takes it knows what it is.
  defp name(sha, type) do
    case MIME.extensions(type) do
      [ending | _] -> "loopyard-#{String.slice(sha, 0, 8)}.#{ending}"
      [] -> "loopyard-#{String.slice(sha, 0, 8)}"
    end
  end

  # `?s=960` asks for a copy at most that many pixels a side, for drawing in
  # the page (`Loopyard.Artifacts.sized/3`); with none, the picture itself.
  defp image(conn, id, sha) do
    case Loopyard.Artifacts.sized(id, sha, side(conn.params["s"])) do
      {:ok, path, type} ->
        conn
        |> put_resp_content_type(type, nil)
        |> put_resp_header("cache-control", "private, max-age=31536000, immutable")
        |> put_resp_header("content-disposition", ~s|inline; filename="#{name(sha, type)}"|)
        |> put_resp_header("x-content-type-options", "nosniff")
        |> put_resp_header("content-security-policy", "default-src 'none'")
        |> send_file(200, path)

      :error ->
        send_resp(conn, 404, "Not found")
    end
  end
end
