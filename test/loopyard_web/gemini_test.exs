defmodule LoopyardWeb.GeminiTest do
  # A Gemini account: its key asked about, kept and changed, and what an
  # agent on it is started with. Google is a stand-in on this machine.
  use Loopyard.Case, async: false
  use LoopyardWeb, :verified_routes

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Loopyard.Gemini.{Catalog, Controls, Credentials, Pricing}

  @endpoint LoopyardWeb.Endpoint
  @key "AQ.Ab8" <> String.duplicate("x", 40)

  setup do
    was = Application.fetch_env!(:loopyard, :gemini_api)
    on_exit(fn -> Application.put_env(:loopyard, :gemini_api, was) end)
    {:ok, conn: Loopyard.TestSession.conn(build_conn())}
  end

  # Answers every request with `status`, and says what was asked.
  defp google(status, body \\ "{}") do
    {:ok, listen} =
      :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true, ip: {127, 0, 0, 1}])

    {:ok, port} = :inet.port(listen)
    test = self()

    start_supervised!(
      Supervisor.child_spec({Task, fn -> serve(listen, status, body, test) end},
        id: make_ref()
      )
    )

    Application.put_env(:loopyard, :gemini_api, "http://127.0.0.1:#{port}")
  end

  defp serve(listen, status, body, test) do
    {:ok, socket} = :gen_tcp.accept(listen)
    {:ok, asked} = :gen_tcp.recv(socket, 0, 5_000)
    send(test, {:asked, asked})

    :gen_tcp.send(
      socket,
      "HTTP/1.1 #{status} X\r\ncontent-type: application/json\r\ncontent-length: #{byte_size(body)}\r\nconnection: close\r\n\r\n#{body}"
    )

    :gen_tcp.close(socket)
    serve(listen, status, body, test)
  end

  defp give(page, key) do
    page |> form("#gemini-key", %{key: key}) |> render_submit()
    render_async(page, 5_000)
  end

  defp accounts, do: Enum.filter(Accounts.list(), &(&1.kind == "gemini"))

  test "a key Google takes becomes an account, and is on no page", %{conn: conn} do
    google(200)
    {:ok, new, _} = live(conn, ~p"/accounts/new")
    assert has_element?(new, ~s|#provider-gemini[href="/accounts/new/gemini"]|)
    assert get(conn, "/icons/providers/gemini.svg").status == 200

    {:ok, page, html} = live(conn, ~p"/accounts/new/gemini/key")
    assert has_element?(page, ~s|#gemini-keys-open[href="https://aistudio.google.com/api-keys"]|)
    assert html =~ "needs billing"

    page |> form("#gemini-key", %{key: "  #{@key}\n"}) |> render_submit()
    assert_redirect(page, 5_000)
    assert [account] = accounts()
    on_exit(fn -> Accounts.remove(account.id) end)
    assert account.name == "Gemini"
    assert Accounts.token(account.id) == {:ok, @key}

    # The key went in a header, not in the address.
    assert_received {:asked, asked}
    [line | _] = String.split(asked, "\r\n")
    refute line =~ @key
    assert String.downcase(asked) =~ "x-goog-api-key: " <> String.downcase(@key)

    {:ok, _, html} = live(conn, ~p"/inference")
    assert html =~ "Google"
    refute html =~ @key
  end

  test "a key Google refuses is not kept, and the page says what to do", %{conn: conn} do
    {:ok, page, _} = live(conn, ~p"/accounts/new/gemini/key")

    assert page |> form("#gemini-key", %{key: "short"}) |> render_submit() =~ "not a whole Gemini"
    openai = "sk-proj-" <> String.duplicate("a", 40)
    assert page |> form("#gemini-key", %{key: openai}) |> render_submit() =~ "not a whole Gemini"

    google(400, ~s({"error":{"details":[{"reason":"API_KEY_INVALID"}]}}))
    assert give(page, @key) =~ "can take a minute"
    google(403)
    assert give(page, @key) =~ "allowed to use the Gemini API"
    google(500)
    assert give(page, @key) =~ "Google answered 500"
    Application.put_env(:loopyard, :gemini_api, "http://127.0.0.1:9")
    assert give(page, @key) =~ "Could not reach Google"
    assert accounts() == []
    # It can be tried again.
    refute has_element?(page, "#gemini-key button[disabled]")
  end

  test "an account is given another key, and only a Gemini one", %{conn: conn} do
    google(200)
    {:ok, account} = Accounts.connect("gemini", "Work", @key)
    on_exit(fn -> Accounts.remove(account.id) end)

    {:ok, settings, _} = live(conn, ~p"/accounts/#{account.id}/settings")
    render_click(settings, "edit", %{"row" => "sign_in"})

    assert has_element?(
             settings,
             ~s|#gemini-sign-in-again[href="/accounts/#{account.id}/gemini"]|
           )

    {:ok, page, html} = live(conn, ~p"/accounts/#{account.id}/gemini/key")
    assert html =~ "Change the key for Work"
    page |> form("#gemini-key", %{key: @key <> "2"}) |> render_submit()
    assert_redirect(page, 5_000)
    assert Accounts.token(account.id) == {:ok, @key <> "2"}
    assert [%{name: "Work"}] = accounts()

    {:ok, claude} = Accounts.add("Claude", "sk-ant-oat01-" <> String.duplicate("a", 80))
    on_exit(fn -> Accounts.remove(claude.id) end)
    assert {:error, {:live_redirect, _}} = live(conn, ~p"/accounts/#{claude.id}/gemini/key")
  end

  test "an agent starts with the key in its environment only" do
    agent = %Loopyard.Agent{
      id: "a",
      account_id: "acc",
      folder: "~/work",
      model: "gemini-4-neon",
      effort: "low",
      session_id: "s1"
    }

    facts = %{"home" => "/home/b", "acp" => %{"command" => "loopyard", "args" => ["acp"]}}
    tools = {%{"command" => "loopyard", "args" => ["mcp"], "env" => %{"A" => "1"}}, "p1"}
    spec = Loopyard.Gemini.launch(agent, @key, facts, tools, nil, "1.6.5")
    assert spec.env["GEMINI_API_KEY"] == @key
    refute Enum.any?(spec.args, &(&1 =~ @key))
    assert spec.cwd == "/home/b/work"
    assert ["--", "agy"] = Enum.take(spec.args, -2)
    line = Enum.join(spec.args, " ")

    for part <- [
          "--antigravity-account acc",
          "--resume s1",
          "--agent-version 1.6.5",
          "--model gemini-4-neon",
          "--effort low"
        ],
        do: assert(line =~ part)

    assert {:error, _} = Loopyard.Gemini.launch(agent, @key, %{}, nil, nil, nil)
  end

  test "names, permissions and prices are Google's own" do
    assert Catalog.name("gemini-4-neon") == "Gemini 4 Neon"
    assert Catalog.name("gpt-6") == nil
    assert Loopyard.Inference.Catalog.name("gemini-3.8-flash") == "Gemini 3.8 Flash"

    options = for v <- ~w(default accept-edits plan new-one), do: %{"value" => v, "name" => v}
    caps = %{"controls" => %{"mode" => %{"value" => "default", "options" => options}}}
    assert [%{key: "mode", choices: choices}] = Controls.choices(caps, nil)
    assert Enum.map(choices, & &1.value) == ~w(default accept-edits plan)
    assert Enum.find(choices, &(&1.value == "accept-edits")).confirm

    usage = %{
      "input_tokens" => 1_000_000,
      "cache_read_input_tokens" => 1_000_000,
      "output_tokens" => 1_000_000
    }

    assert_in_delta Pricing.estimate("gemini-4-neon", usage), 18.15, 0.0001
    assert Pricing.estimate("gemini-3.1-pro", usage) == nil
    assert {:error, _} = Credentials.parse("two words that are long enough")
  end
end
