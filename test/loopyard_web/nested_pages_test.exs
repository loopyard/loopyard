defmodule LoopyardWeb.NestedPagesTest do
  # The pages inside a machine and an account: each is about that one thing
  # alone, says so, leads to the whole, and goes back to where it came from.
  use Loopyard.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @endpoint LoopyardWeb.Endpoint

  setup do
    {other, _link} = joined("other-#{System.unique_integer([:positive])}")
    on_exit(fn -> Machines.remove(other.id) end)
    {:ok, conn: Loopyard.TestSession.conn(build_conn()), other: other}
  end

  defp back(view), do: view |> element("#page-up") |> render()

  test "a machine's agents are its own only, with the way to them all", ctx do
    agent = agent(ctx, %{"name" => "crunch"})

    {:ok, here, _} = live(ctx.conn, "/machines/#{ctx.machine.id}/agents")
    assert page_title(here) =~ "Agents on #{ctx.machine.name}"
    assert has_element?(here, "#fleet-agent-#{agent.id}")
    assert has_element?(here, ~s|a[data-shell="push"][href="/activity"]|, "See")
    assert back(here) =~ ~s|href="/machines/#{ctx.machine.id}"|

    {:ok, there, _} = live(ctx.conn, "/machines/#{ctx.other.id}/agents")
    refute has_element?(there, "#fleet-agent-#{agent.id}")
  end

  test "an account's agents are its own only", ctx do
    agent = agent(ctx, %{"name" => "crunch"})
    {:ok, view, _} = live(ctx.conn, "/accounts/#{agent.account_id}/agents")
    assert has_element?(view, "#fleet-agent-#{agent.id}")
    assert back(view) =~ ~s|href="/accounts/#{agent.account_id}"|

    {:ok, spare} =
      Loopyard.Accounts.add(
        "spare-#{System.unique_integer([:positive])}",
        "sk-ant-tok-s-" <> String.duplicate("x", 40)
      )

    on_exit(fn -> Loopyard.Accounts.remove(spare.id) end)
    {:ok, view, _} = live(ctx.conn, "/accounts/#{spare.id}/agents")
    refute has_element?(view, "#fleet-agent-#{agent.id}")
  end

  test "every page of a machine names it and goes back to it", ctx do
    for part <- ~w(cpu memory disk agents ports software connection settings) do
      {:ok, view, _} = live(ctx.conn, "/machines/#{ctx.machine.id}/#{part}")
      assert page_title(view) =~ ctx.machine.name, part
      assert back(view) =~ ~s|href="/machines/#{ctx.machine.id}"|, part
    end
  end

  test "a machine or port that is not there is said, on every page of it", ctx do
    for part <- ["" | ~w(/cpu /memory /disk /software /connection /settings)] do
      {:ok, _view, html} = live(ctx.conn, "/machines/nope#{part}")
      assert html =~ "There is no such machine", part
    end

    for part <- ~w(agents ports) do
      assert {:error, {:live_redirect, %{to: "/machines"}}} =
               live(ctx.conn, "/machines/nope/#{part}")
    end

    assert {:error, {:live_redirect, %{to: "/inference"}}} =
             live(ctx.conn, "/accounts/nope/agents")

    for part <- ["", "/sharing", "/details"] do
      {:ok, _view, html} = live(ctx.conn, "/ports/1#{part}")
      assert html =~ "not serving a port here now", part
    end
  end
end
