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

  test "adding an account offers Codex, whose page takes an API key", %{conn: conn} do
    {:ok, new, _html} = live(conn, ~p"/accounts/new")
    assert has_element?(new, ~s|#add-codex a[href="/accounts/new/codex"]|)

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
    {:ok, _view, html} = live(conn, ~p"/inference")
    refute html =~ key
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
