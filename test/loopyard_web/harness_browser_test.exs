defmodule LoopyardWeb.HarnessBrowserTest do
  @moduledoc """
  Test the browser, LiveView and runner together, with only the two provider
  executables replaced. No owner session or provider account is required.
  """
  use Loopyard.Case, async: false
  alias LoopyardWeb.{Endpoint, Session}

  @moduletag :harness_browser
  @moduletag timeout: 240_000

  @tag :tmp_dir
  test "two viewers, unsent work and live session UI survive both provider moves", ctx do
    install_bridge(ctx, "fake_codex_session")
    {:ok, codex} = Accounts.add_codex("Codex", "sk-proj-" <> String.duplicate("x", 40))
    on_exit(fn -> Accounts.remove(codex.id) end)
    %{id: id} = agent(ctx, %{"name" => "Inbox"})
    context = "save bluefin\n" <> Enum.map_join(1..25, "\n", &"Inbox check #{&1}")

    for text <- [context, "show controls"] do
      :ok = Agents.send_message(id, text)
      eventually(fn -> Agents.summary(id).session.ready end, "Claude is ready", 800)
    end

    proc = Agents.proc_id(Agents.get(id))
    port = Application.fetch_env!(:loopyard, :port)
    assert port != 4040
    Machines.local()
    project = Path.join(ctx.tmp_dir, "Storefront")
    File.mkdir_p!(project)

    on_exit(fn ->
      for a <- Agents.list(), a.folder == project, do: Agents.archive(a.id)
    end)

    {output, exit} =
      System.cmd("node", ["test/harness.mjs", Integer.to_string(port), id, ctx.a.id, codex.id],
        env: [
          {"VIEWER_1", cookie("Casey")},
          {"VIEWER_2", cookie("Alex")},
          {"PROJECT", project},
          {"LOCAL_PROJECT", Loopyard.Folders.tilde(project)},
          {"MACHINE", ctx.machine.id}
        ],
        stderr_to_stdout: true
      )

    if exit != 0 do
      lifecycle =
        for %{"k" => "note", "e" => event, "t" => time} <- Agents.Log.read(id),
            do: {event, time}

      flunk(output <> "\nLifecycle " <> inspect(lifecycle))
    end

    assert Agents.get(id).account_id == ctx.a.id
    assert [created] = Enum.filter(Agents.list(), &(&1.folder == project))
    assert created.account_id == codex.id
    assert created.machine_id == ctx.machine.id
    assert created.group == "Shop"
    assert created.name == "Storefront"
    refute Agents.proc_id(Agents.get(id)) == proc
    events = Agents.Log.read(id)
    assert Enum.count(events, &(&1["e"] == "moved")) == 2
    assert Enum.count(events, &(&1["ly"] == "rebuild")) == 2
    assert Enum.count(events, &(&1["native"] == true)) == 1
  end

  # Session cookies belong to this fresh test home. Only pass them in the
  # child environment and never write storage state to disk.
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
