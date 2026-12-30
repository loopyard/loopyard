defmodule LoopyardWeb.ReconnectTest do
  # An agent whose account cannot sign in: the red badge, and one press to
  # where it is signed in again and back.
  use Loopyard.Case, async: false
  use LoopyardWeb, :verified_routes

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Loopyard.Accounts

  @endpoint LoopyardWeb.Endpoint

  setup do
    {:ok, conn: Loopyard.TestSession.conn(build_conn())}
  end

  defp chatgpt do
    {:ok, account} =
      Accounts.add_codex("ChatGPT", Jason.encode!(%{"tokens" => %{"refresh_token" => "r"}}))

    on_exit(fn -> Accounts.remove(account.id) end)
    account
  end

  test "a refused ChatGPT account: red on its agents, Reconnect, and back to the agent",
       %{conn: conn} = ctx do
    account = chatgpt()
    agent = agent(ctx, %{"account_id" => account.id})
    {:ok, page, _} = live(conn, ~p"/agents/#{agent.id}")
    refute has_element?(page, "#signed-out")

    Accounts.refuse(account.id, "OpenAI no longer accepts this sign-in.")
    eventually(fn -> has_element?(page, "#signed-out", "Can't sign in") end)
    to = "/accounts/#{account.id}/codex?agent=#{agent.id}"
    assert has_element?(page, ~s|#reconnect[href="#{to}"]|, "Reconnect")

    {:ok, sign_in, _} = live(conn, to)
    assert has_element?(sign_in, ~s|a[href="/agents/#{agent.id}"]|)

    send(sign_in.pid, {:codex_sign_in, %{phase: :done, target: {:account, account.id}}})
    assert_redirect(sign_in, ~p"/agents/#{agent.id}")

    {:ok, _} = Accounts.renew_codex(account.id, ~s({"tokens":{"refresh_token":"new"}}))
    eventually(fn -> not has_element?(page, "#signed-out") end)
  end

  test "a Claude account is signed in on its own page, and goes back too", %{conn: conn} = ctx do
    agent = agent(ctx)
    Accounts.refuse(ctx.a.id, "Anthropic no longer accepts this sign-in.")
    {:ok, page, _} = live(conn, ~p"/agents/#{agent.id}")
    to = "/accounts/#{ctx.a.id}?sign_in=now&agent=#{agent.id}"
    eventually(fn -> has_element?(page, ~s|#reconnect[href="#{to}"]|) end)

    {:ok, account, html} = live(conn, to)
    assert html =~ "can&#39;t run agents"
    send(account.pid, {:sign_in, %{phase: :done, target: {:account, ctx.a.id}}})
    assert_redirect(account, ~p"/agents/#{agent.id}")
  end

  test "an agent named in the address that is not one is not gone back to", %{conn: conn} do
    account = chatgpt()
    {:ok, page, _} = live(conn, "/accounts/#{account.id}/codex?agent=//example.com")
    refute has_element?(page, ~s|a[href*="example.com"]|)
    send(page.pid, {:codex_sign_in, %{phase: :done, target: {:account, account.id}}})
    assert_redirect(page, ~p"/accounts/#{account.id}")
  end
end
