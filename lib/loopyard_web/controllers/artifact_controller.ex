defmodule LoopyardWeb.ArtifactController do
  @moduledoc """
  Serves agent-scoped images and attachments. A file is addressed only by
  agent and content hash; nothing in the request can name a path.
  """
  use LoopyardWeb, :controller

  def show(conn, %{"id" => id, "sha" => sha}), do: image(conn, id, sha)

  # Completed uploads can be opened by the native viewer. Only the person
  # who attached one can preview it, and only until it is sent or dropped.
  def attached(conn, %{"id" => id, "ref" => ref}) do
    with true <- Loopyard.id?(id),
         %{archived: false} <- Loopyard.Agents.get(id),
         %{} = file <-
           Loopyard.Attached.preview(id, conn.assigns.person.id, ref),
         true <- File.regular?(file.path),
         true <- Loopyard.Attached.previewable?(file) do
      filename =
        if LoopyardRunner.Outbox.valid?(file.name), do: file.name, else: name(ref, file.type)

      conn
      |> put_resp_header("cache-control", "private, no-store")
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_header("content-security-policy", "default-src 'none'")
      |> send_download({:file, file.path},
        filename: filename,
        content_type: file.type,
        disposition: :inline
      )
    else
      _ -> send_resp(conn, 404, "Not found")
    end
  end

  # The same image for someone following with a watch link: the token says
  # which agent, and only that agent's images are looked up.
  def watch(conn, %{"token" => token, "sha" => sha}) do
    case Loopyard.Agents.watched(token) do
      %{id: id} -> image(conn, id, sha)
      nil -> send_resp(conn, 404, "Not found")
    end
  end

  # What the file is called once it is saved or shared: short, and with the
  # ending its kind has, so whatever takes it knows what it is.
  defp name(sha, type) do
    case MIME.extensions(type) do
      [ending | _] -> "loopyard-#{String.slice(sha, 0, 8)}.#{ending}"
      [] -> "loopyard-#{String.slice(sha, 0, 8)}"
    end
  end

  # `?w=960` asks for a copy at most that many pixels wide, for drawing in
  # the page (`Loopyard.Artifacts.sized/3`); with none, the picture itself.
  defp image(conn, id, sha) do
    case Loopyard.Artifacts.sized(id, sha, conn.params["w"]) do
      {:ok, path, type} ->
        filename = conn.params["name"]
        filename = if LoopyardRunner.Outbox.valid?(filename), do: filename, else: name(sha, type)

        inline =
          Loopyard.Artifacts.image?(type) or
            type in [
              "application/pdf",
              "audio/mpeg",
              "audio/mp4",
              "audio/wav",
              "video/mp4",
              "video/quicktime"
            ]

        conn
        |> put_resp_header("cache-control", "private, max-age=31536000, immutable")
        |> put_resp_header("x-content-type-options", "nosniff")
        |> put_resp_header("content-security-policy", "default-src 'none'")
        |> send_download({:file, path},
          filename: filename,
          content_type: type,
          disposition: if(inline, do: :inline, else: :attachment)
        )

      :error ->
        send_resp(conn, 404, "Not found")
    end
  end
end
