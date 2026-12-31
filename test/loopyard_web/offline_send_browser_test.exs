defmodule LoopyardWeb.OfflineSendBrowserTest do
  @moduledoc """
  Send with no connection, in WebKit (`test/offline_send.mjs`).
  """
  use Loopyard.Case, async: false
  alias LoopyardWeb.{Endpoint, Session}

  @moduletag :harness_browser
  @moduletag timeout: 180_000

  test "Send with no connection waits its turn, frees the box, and each goes once", ctx do
    port = Application.fetch_env!(:loopyard, :port)
    assert port != 4040
    viewer = cookie("Casey")

    # An agent each, at the same time.
    for tag <- ["phone", "desk"] do
      %{id: id} = agent(ctx, %{"name" => "Plane " <> tag})

      {id,
       Task.async(fn ->
         System.cmd("node", ["test/offline_send.mjs", Integer.to_string(port), id, tag],
           env: [{"VIEWER", viewer}],
           stderr_to_stdout: true
         )
       end)}
    end
    |> Enum.each(fn {id, task} ->
      {output, exit} = Task.await(task, 120_000)
      assert exit == 0, output
      sent = for %{kind: :user} = item <- Agents.view(id).items, do: String.trim(item.text)
      assert length(sent) == 9
      assert sent == Enum.uniq(sent)
    end)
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
