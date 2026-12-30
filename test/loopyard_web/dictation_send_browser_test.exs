defmodule LoopyardWeb.DictationSendBrowserTest do
  @moduledoc """
  Send pressed while dictation listens, in WebKit (`test/dictation_send.mjs`):
  the message shows at once, takes the last words with it, goes however noisy
  the room is, and each goes once.
  """
  use Loopyard.Case, async: false
  alias LoopyardWeb.{Endpoint, Session}

  @moduletag :harness_browser
  @moduletag timeout: 180_000

  test "Send while dictating always sends, and says so at once", ctx do
    %{id: id} = agent(ctx, %{"name" => "Spoken"})
    port = Application.fetch_env!(:loopyard, :port)
    assert port != 4040

    {output, exit} =
      System.cmd("node", ["test/dictation_send.mjs", Integer.to_string(port), id],
        env: [{"VIEWER", cookie("Casey")}],
        stderr_to_stdout: true
      )

    assert exit == 0, output
    sent = for %{kind: :user} = item <- Agents.view(id).items, do: String.trim(item.text)

    for tag <- ["desk", "phone"] do
      assert Enum.filter(sent, &(&1 =~ tag)) == [
               "alpha words #{tag} and the last",
               "beta words #{tag}",
               "gamma words #{tag}",
               "delta words #{tag}",
               "epsilon words #{tag}"
               | if(tag == "phone", do: ["zeta words phone", "eta words phone"], else: [])
             ]
    end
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
