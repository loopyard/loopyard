defmodule LoopyardWeb.TailBrowserTest do
  @moduledoc """
  Following the end of a conversation in WebKit (`test/tail.mjs`), on the
  agent's page and a watch link's, while output streams in: a move up of a
  few pixels lets go at once and holds, the arrow and the very end take
  hold again.
  """
  use Loopyard.Case, async: false
  alias LoopyardWeb.{Endpoint, Session}

  @moduletag :harness_browser
  @moduletag timeout: 300_000

  test "a reader who moves up from the end is let go at once, on both pages", ctx do
    agent = agent(ctx, %{"name" => "streaming"})
    file = Loopyard.Agents.Log.file(agent.id)
    File.mkdir_p!(Path.dirname(file))

    File.write!(
      file,
      for i <- 1..200 do
        message = %{
          "type" => "user",
          "message" => %{
            "role" => "user",
            "content" => [%{"type" => "text", "text" => "note #{i}."}]
          }
        }

        [Jason.encode!(%{"k" => "in", "n" => i, "t" => Loopyard.now(), "m" => message}), ?\n]
      end
    )

    {:ok, token} = Loopyard.Agents.watch_link(agent.id)
    port = Application.fetch_env!(:loopyard, :port)
    assert port != 4040

    # Output, all the while: a paragraph or two every 150 ms.
    streaming = Task.async(fn -> stream(agent.id, 0) end)

    {output, exit} =
      System.cmd(
        "node",
        ["test/tail.mjs", Integer.to_string(port), "/agents/#{agent.id}", "/watch/#{token}"],
        env: [{"VIEWER", cookie("Reader")}],
        stderr_to_stdout: true
      )

    Task.shutdown(streaming, :brutal_kill)
    assert exit == 0, output
  end

  defp stream(id, i) do
    text =
      Enum.map_join(1..(rem(i, 3) + 1), "\n\n", &"Output #{i}, paragraph #{&1}, as it comes.")

    item = %{id: "a:stream-#{i}", kind: :text, text: text, parent: nil, images: []}
    Loopyard.broadcast("agent:" <> id, {:agent_items, id, [item]})
    Process.sleep(150)
    stream(id, i + 1)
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
