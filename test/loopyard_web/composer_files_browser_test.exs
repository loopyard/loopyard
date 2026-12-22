defmodule LoopyardWeb.ComposerFilesBrowserTest do
  @moduledoc """
  2026-12-22: a message on the Design agent said "Sending attachment…" for
  good, over one picture and one blank tile with a broken-picture sign. A
  file the device could no longer read never came up, and the message
  waited for it at every load. In WebKit against the isolated server:
  files that cannot be read, and uploads that stop (test/composer_files.mjs).
  """
  use Loopyard.Case, async: false
  alias LoopyardWeb.{Endpoint, Session}

  @moduletag :harness_browser
  @moduletag timeout: 180_000

  setup do
    before = Application.get_env(:loopyard, :upload_stall_ms)
    Application.put_env(:loopyard, :upload_stall_ms, 1_500)
    on_exit(fn -> Application.put_env(:loopyard, :upload_stall_ms, before) end)
  end

  test "a file that cannot be read or does not come up never holds a message", ctx do
    %{id: id} = agent(ctx, %{"name" => "Design"})
    port = Application.fetch_env!(:loopyard, :port)
    assert port != 4040

    {output, exit} =
      System.cmd("node", ["test/composer_files.mjs", Integer.to_string(port), id],
        env: [{"VIEWER", cookie("Casey")}],
        stderr_to_stdout: true
      )

    assert exit == 0, output

    sent =
      for %{kind: :user} = item <- Agents.view(id).items,
          do: {item.text, Enum.map(item[:files] || [], & &1.name) ++ image_names(item)}

    for tag <- ["desk", "phone"] do
      assert {_, files} = Enum.find(sent, &(elem(&1, 0) == "one " <> tag))
      refute Enum.any?(files, &String.starts_with?(&1 || "", "gone"))
      assert Enum.find(sent, &(elem(&1, 0) == "two " <> tag))
      assert {_, []} = Enum.find(sent, &(elem(&1, 0) == "three " <> tag))
      assert {_, []} = Enum.find(sent, &(elem(&1, 0) == "five " <> tag))
    end
  end

  defp image_names(item), do: Enum.map(item[:images] || [], &(&1[:name] || "picture"))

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
