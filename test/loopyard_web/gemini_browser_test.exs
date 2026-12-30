defmodule LoopyardWeb.GeminiBrowserTest do
  @moduledoc """
  A key added in the browser, then an agent on it: the server, the runner's
  bridge and Google's real Antigravity CLI, with only Google's API replaced.
  No account is used. Signing in is walked as far as Google refusing a
  made-up code, the one thing sent to Google. Asked for by name:

      ANTIGRAVITY=/path/to/agy NODE_PATH=/path/to/node_modules \\
        mix test --only harness_browser test/loopyard_web/gemini_browser_test.exs
  """
  use Loopyard.Case, async: false
  alias LoopyardWeb.{Endpoint, Session}

  @moduletag :harness_browser
  @moduletag timeout: 180_000

  @tag :tmp_dir
  test "a key is refused, taken, and runs an agent that asks", ctx do
    agy = System.get_env("ANTIGRAVITY") || flunk("ANTIGRAVITY names no program")
    api = google(ctx.tmp_dir)
    was = Application.fetch_env!(:loopyard, :gemini_api)
    Application.put_env(:loopyard, :gemini_api, api)
    on_exit(fn -> Application.put_env(:loopyard, :gemini_api, was) end)

    sign_in = [agy, "acp", "--disable-telemetry", "--login", "--gemini-dir"]
    Application.put_env(:loopyard, :gemini_sign_in_command, sign_in)
    on_exit(fn -> Application.delete_env(:loopyard, :gemini_sign_in_command) end)

    browse(["key"])
    assert [account] = Enum.filter(Accounts.list(), &(&1.kind == "gemini"))
    on_exit(fn -> Accounts.remove(account.id) end)

    bridge = %{
      "command" => System.find_executable("elixir"),
      "args" => [
        "--erl",
        "+S 2:2",
        "-pa",
        Application.app_dir(:loopyard_runner, "ebin"),
        "-e",
        ~s|{flags, _} = Enum.split_while(System.argv(), &(&1 != "--")); LoopyardRunner.Acp.main(flags ++ ["--", System.fetch_env!("AGY")])|,
        "--",
        "--home",
        Path.join(ctx.tmp_dir, "runner")
      ],
      "env" => %{"AGY" => agy, "GOOGLE_GEMINI_BASE_URL" => api}
    }

    Machines.learned(ctx.machine.id, &Map.put(&1, "acp", bridge))
    eventually(fn -> Machines.facts(ctx.machine.id)["acp"] == bridge end)
    work = Path.join(ctx.tmp_dir, "work")
    File.mkdir_p!(work)

    %{id: id} =
      agent(ctx, %{"name" => "Neon", "folder" => work, "account_id" => account.id})

    browse(["agent", id])
    assert File.read!(Path.join(work, "made.txt")) == "hello\n"
    refute File.read!(Path.join(Loopyard.path(["agents", id]), "log.jsonl")) =~ "taken-by-google"
  end

  defp google(dir) do
    file = Path.join(dir, "port")

    port =
      Port.open({:spawn_executable, System.find_executable("python3")}, [
        :binary,
        args: [Path.expand("../support/fake_gemini_api.py", __DIR__), file]
      ])

    {:os_pid, pid} = Port.info(port, :os_pid)
    on_exit(fn -> System.cmd("kill", [Integer.to_string(pid)], stderr_to_stdout: true) end)
    eventually(fn -> match?({:ok, <<_, _::binary>>}, File.read(file)) end)
    "http://127.0.0.1:" <> File.read!(file)
  end

  defp browse([step | rest]) do
    port = Application.fetch_env!(:loopyard, :port)
    assert port != 4040

    {output, exit} =
      System.cmd("node", ["test/gemini.mjs", step, Integer.to_string(port) | rest],
        env: [
          {"VIEWER", cookie()},
          {"BAD_KEY", "refused-by-google-0000000000"},
          {"GOOD_KEY", "taken-by-google-0000000000"}
        ],
        stderr_to_stdout: true
      )

    assert exit == 0, output
  end

  # A session of this test's own fresh home, never written to disk.
  defp cookie do
    {_, _, secret} = Loopyard.TestSession.device("Casey")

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
