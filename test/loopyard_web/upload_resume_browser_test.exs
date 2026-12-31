defmodule LoopyardWeb.UploadResumeBrowserTest do
  @moduledoc """
  A file on its way up, in WebKit (`test/upload_resume.mjs`).
  """
  use Loopyard.Case, async: false
  alias LoopyardWeb.{Endpoint, Session}

  @moduletag :harness_browser
  @moduletag timeout: 180_000

  test "an upload says how far it is, goes on after a dropped link, and arrives whole", ctx do
    port = Application.fetch_env!(:loopyard, :port)
    assert port != 4040
    %{id: id} = agent(ctx, %{"name" => "Browser"})

    {output, exit} =
      System.cmd("node", ["test/upload_resume.mjs", Integer.to_string(port), id],
        env: [{"VIEWER", cookie("Casey")}],
        stderr_to_stdout: true
      )

    assert exit == 0, output
    assert [%{files: [file]}] = for(%{kind: :user} = item <- Agents.view(id).items, do: item)
    assert file.name =~ "ScreenRecording"
    # Taken, so nothing of it is left on its way.
    assert Path.wildcard(Loopyard.path(["agents", id, "arriving", "*", "*"])) == []
  end

  defp cookie(name) do
    {_, _, secret} = Loopyard.TestSession.device(name)

    conn =
      Plug.Test.conn(:get, "/")
      |> Map.put(:secret_key_base, Endpoint.config(:secret_key_base))
      |> Session.call([])
      |> Plug.Conn.fetch_session()
      |> Plug.Conn.put_session("device", secret)
      |> Plug.Conn.send_resp(200, "")

    conn.resp_cookies[Session.name(:http)].value
  end
end
