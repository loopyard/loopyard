defmodule LoopyardWeb.CodexPagesTest do
  # Codex on the pages: adding an account, and a machine's coding agents.
  use Loopyard.Case, async: false

  use LoopyardWeb, :verified_routes

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @endpoint LoopyardWeb.Endpoint

  setup do
    {:ok, conn: Loopyard.TestSession.conn(build_conn())}
  end

  test "adding an account starts with whose it is, and Codex's page takes an API key", %{
    conn: conn
  } do
    {:ok, new, html} = live(conn, ~p"/accounts/new")
    assert has_element?(new, ~s|#providers a#provider-claude[href="/accounts/new/claude"]|)
    assert has_element?(new, ~s|#providers a#provider-codex[href="/accounts/new/codex"]|)
    assert html =~ "Anthropic" and html =~ "OpenAI"

    {:ok, codex, html} = live(conn, ~p"/accounts/new/codex")
    # The steps, each named for where it happens.
    assert html =~ "Open OpenAI&#39;s sign-in page"
    assert html =~ "Enter this code there"

    assert codex |> form("#codex-key", %{key: "not a key"}) |> render_submit() =~
             "not an OpenAI API key"

    key = "sk-proj-" <> String.duplicate("a", 40)
    codex |> form("#codex-key", %{key: key}) |> render_submit()
    account = Enum.find(Accounts.list(), &Accounts.codex?/1)
    assert account
    on_exit(fn -> Accounts.remove(account.id) end)
    # The key itself is never on a page.
    {:ok, inference, html} = live(conn, ~p"/inference")
    refute html =~ key

    # On Inference it says whose it is, and is counted in tokens: Codex says
    # no price, so none is shown, and its limits come once an agent runs.
    row = inference |> element("#account-#{account.id}") |> render()
    assert row =~ "OpenAI"
    assert row =~ "0 tokens"
    refute row =~ "$"
    assert row =~ "Read when an agent runs"

    # Its own page says it is Codex, and signs it in again with OpenAI's
    # steps, not Claude's.
    {:ok, page, html} = live(conn, ~p"/accounts/#{account.id}")
    assert html =~ "Codex login"
    render_click(page, "edit", %{"row" => "sign_in"})
    assert has_element?(page, ~s|#codex-sign-in-again[href="/accounts/#{account.id}/codex"]|)

    {:ok, again, html} = live(conn, ~p"/accounts/#{account.id}/codex")
    assert html =~ "Sign in to #{account.name} again"
    assert html =~ "Enter this code there"
    refute has_element?(again, "#codex-key")
  end

  test "the account sheet moves a Claude agent to a ChatGPT sign-in", %{conn: conn} = ctx do
    auth = Jason.encode!(%{"tokens" => %{"refresh_token" => "test-refresh-token"}})
    {:ok, codex} = Accounts.add_codex("Codex", auth)
    on_exit(fn -> Accounts.remove(codex.id) end)
    agent = agent(ctx)
    {:ok, sheet, _} = live(conn, "/agents/#{agent.id}/account")
    choice = ~s|[data-account-choice="#{codex.id}"]|
    refute sheet |> element(choice) |> render_click() =~ "no working sign-in"
    eventually(fn -> Agents.get(agent.id).account_id == codex.id end)
    eventually(fn -> has_element?(sheet, choice <> "[aria-checked=true]") end)
  end

  test "an agent can move to a Codex API key and back to Claude", ctx do
    {:ok, codex} = Accounts.add_codex("Codex", "sk-proj-" <> String.duplicate("x", 40))
    on_exit(fn -> Accounts.remove(codex.id) end)
    agent = agent(ctx)
    assert :ok = Agents.move(agent.id, codex.id)
    eventually(fn -> Agents.get(agent.id).account_id == codex.id end)
    assert :ok = Agents.move(agent.id, ctx.a.id)
    eventually(fn -> Agents.get(agent.id).account_id == ctx.a.id end)
  end

  test "a failed Codex start leaves the queued message retryable without Claude's wait",
       %{conn: conn} = ctx do
    {:ok, codex} = Accounts.add_codex("Codex", "sk-proj-" <> String.duplicate("x", 40))
    on_exit(fn -> Accounts.remove(codex.id) end)
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "resets 3600")
    eventually(fn -> is_integer(Agents.summary(agent.id).status.resumes_in) end)
    {:ok, chat, _} = live(conn, "/agents/#{agent.id}")
    path = "/agents/#{agent.id}/account"
    assert has_element?(chat, ~s|[data-wait] a[href="#{path}"][data-shell="sheet"]|)
    {:ok, picker, _} = live(conn, path)
    assert has_element?(picker, ~s|#account-sheet[data-shell-present="sheet"]|)

    assert has_element?(
             picker,
             ~s|#account-sheet a[href="/agents/#{agent.id}"]:not([data-shell])|,
             "Back to conversation"
           )

    picker |> element(~s|[data-account-choice="#{codex.id}"]|) |> render_click()
    eventually(fn -> Agents.get(agent.id).account_id == codex.id and phase(agent.id) == :idle end)
    assert [%{status: :passed}] = items(agent.id, :wait)
    assert %{status: %{limited: nil, resumes_in: nil}, model_now: nil} = Agents.summary(agent.id)
    :ok = Agents.send_message(agent.id, "Still there?")
    eventually(fn -> phase(agent.id) == :idle end)
    {:ok, page, _} = live(conn, "/agents/#{agent.id}")
    assert has_element?(page, "#working", "Waiting to start")
    assert has_element?(page, "#using-menu", "GPT-6.3 Astra")
    refute has_element?(page, "#using-menu", "Opus")
    before = Agents.get(agent.id).incarnation
    page |> element("#queue button[phx-click=send_now]") |> render_click()
    eventually(fn -> Agents.get(agent.id).incarnation == before + 1 end)
    assert Agents.summary(agent.id).status.queued == 1
  end

  @tag :tmp_dir
  test "a Codex image view reaches the chat as an agent-scoped artifact",
       %{conn: conn, tmp_dir: dir} = ctx do
    {:ok, codex} = Accounts.add_codex("Codex", "sk-proj-" <> String.duplicate("x", 40))
    on_exit(fn -> Accounts.remove(codex.id) end)

    bytes =
      Base.decode64!(
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
      )

    File.write!(Path.join(dir, "shot.png"), bytes)

    # Use the real ACP bridge with a stand-in for just the provider.
    fixture = Path.expand("../support/fake_codex_image", __DIR__)
    ebin = Application.app_dir(:loopyard_runner, "ebin")

    bridge = %{
      "command" => System.find_executable("elixir"),
      "args" => [
        "--erl",
        "+S 2:2",
        "-pa",
        ebin,
        "-e",
        ~s|LoopyardRunner.Acp.main(["--", "/bin/sh", hd(System.argv()), "shot.png"])|,
        "--",
        fixture
      ]
    }

    Machines.learned(ctx.machine.id, &Map.put(&1, "acp", bridge))
    eventually(fn -> Machines.facts(ctx.machine.id)["acp"] == bridge end)
    agent = agent(ctx, %{"folder" => dir, "account_id" => codex.id})
    {:ok, chat, _} = live(conn, "/agents/#{agent.id}")
    :ok = Agents.send_message(agent.id, "Show me the screenshot")
    eventually(fn -> has_element?(chat, "[data-pictures] img") end)

    [_, url] =
      Regex.run(~r|<img src="(/agents/#{agent.id}/artifacts/[0-9a-f]{64})\?w=960"|, render(chat))

    assert get(conn, url).resp_body == bytes
    refute Jason.encode!(Loopyard.Agents.Log.read(agent.id)) =~ "iVBORw0KGgo"
  end

  test "only the local packed server supplies a missing bridge" do
    alias Loopyard.LocalRunner
    exe = "/test/loopyard"
    facts = %{"home" => "/test"}
    supplied = LocalRunner.with_bridge("local", facts, exe)
    assert %{"command" => ^exe, "args" => ["runner", "acp", "--home", home]} = supplied["acp"]
    assert home == Loopyard.path("runner")
    assert LocalRunner.with_bridge("remote", facts, exe) == facts
    assert LocalRunner.with_bridge("local", facts, nil) == facts
    assert LocalRunner.with_bridge("local", supplied, "/another") == supplied
  end

  test "OpenAI's models are said as people say them" do
    assert LoopyardWeb.UI.Words.model_name("gpt-6.3-astra") == "GPT-6.3 Astra"
    assert LoopyardWeb.UI.Words.model_name("claude-sonnet-5-5") == "Sonnet 5.5"
  end

  test "signing in again is only for a Codex account that is there", %{conn: conn} do
    {:ok, claude} = Accounts.add("Claude test", "sk-ant-oat01-" <> String.duplicate("b", 40))
    on_exit(fn -> Accounts.remove(claude.id) end)

    assert {:error, {:live_redirect, %{to: "/inference"}}} =
             live(conn, ~p"/accounts/#{claude.id}/codex")
  end

  test "a machine says which coding agents it has, and installs one it lacks", ctx do
    {:ok, machine, _html} = live(ctx.conn, ~p"/machines/#{ctx.machine.id}")
    assert has_element?(machine, "#machine-coding-agents #coding-agent-claude")
    assert has_element?(machine, "#machine-coding-agents #coding-agent-codex")

    # The test runner says nothing of how to start one (no "acp" fact): it is
    # told so, rather than left waiting.
    unless get_in(Machines.facts(ctx.machine.id), ["acp", "agents", "codex-acp"]) do
      html = machine |> element("#coding-agent-codex button", "Install") |> render_click()
      assert html =~ "too old to install agents" or html =~ "Installing"
    end
  end

  test "an install runs as a process of its own on the machine" do
    facts = %{
      "home" => "/h",
      "acp" => %{
        "command" => "/bin/loopyard",
        "args" => ["runner", "acp", "--home", "/h/r"],
        "env" => %{}
      }
    }

    assert %{cmd: "/bin/loopyard", args: ["runner", "install-agent", "codex"], cwd: "/h"} =
             Loopyard.Installs.spec(facts, "codex")

    assert Loopyard.Installs.spec(%{}, "codex") == nil
    assert Loopyard.Installs.proc?("install-codex-abc")
    refute Loopyard.Installs.proc?("abc.1")
  end
end
