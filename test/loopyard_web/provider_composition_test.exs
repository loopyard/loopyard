defmodule LoopyardWeb.ProviderCompositionTest do
  use Loopyard.Case, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  @endpoint LoopyardWeb.Endpoint

  test "provider boundaries protect existing credentials in both directions", ctx do
    key = "sk-proj-" <> String.duplicate("k", 40)
    {:ok, account} = Accounts.add_codex("", key)
    on_exit(fn -> Accounts.remove(account.id) end)
    {:ok, token} = Accounts.token(ctx.a.id)
    assert :error = Accounts.renew(account.id, token)
    assert :error = Accounts.renew_codex(ctx.a.id, key)
    assert {:error, _} = Accounts.add_codex("", token)
    assert {:error, _} = Accounts.add_codex("", Jason.encode!(%{"OPENAI_API_KEY" => token}))
    assert {:error, _} = Loopyard.SignIn.start({:account, account.id})
    assert {:ok, ^key} = Accounts.token(account.id)
    assert {:ok, ^token} = Accounts.token(ctx.a.id)
    assert Accounts.checkable?(ctx.a)
    refute Accounts.checkable?(account)
  end

  test "unrelated windows cannot consume another account's sign-in", ctx do
    conn = Loopyard.TestSession.conn(build_conn())
    {:ok, codex} = Accounts.add_codex("", "sk-proj-" <> String.duplicate("c", 40))
    on_exit(fn -> Accounts.remove(codex.id) end)
    {:ok, inference, _} = live(conn, "/inference")
    {:ok, picker, _} = live(conn, "/accounts/new")
    {:ok, claude, _} = live(conn, "/accounts/new/claude")
    {:ok, add, _} = live(conn, "/accounts/new/codex")
    {:ok, renew, _} = live(conn, "/accounts/#{codex.id}/codex")

    Loopyard.broadcast(
      "sign_in",
      {:sign_in,
       %{phase: :done, target: {:account, ctx.a.id}, account: ctx.a.id, url: nil, error: nil}}
    )

    send(add.pid, {:codex_sign_in, %{phase: :done, target: {:account, codex.id}}})
    send(renew.pid, {:codex_sign_in, %{phase: :done, target: {:new, ""}, account: codex.id}})
    assert render(inference) =~ "Inference"
    assert has_element?(picker, "#provider-codex")
    assert has_element?(claude, "#sign-in-code")
    assert has_element?(add, "#codex-key")
    refute has_element?(renew, "#codex-key")
    before = Accounts.list()
    render_submit(renew, "key", %{"key" => "sk-proj-" <> String.duplicate("d", 40)})
    assert Accounts.list() == before
  end

  test "a stale code and cancel leave the active sign-in intact", ctx do
    alias Loopyard.SignIn

    Application.put_env(:loopyard, :sign_in_command, [
      "/bin/sh",
      "-c",
      "echo https://claude.test/oauth/authorize?x=1; sleep 30"
    ])

    on_exit(fn ->
      Application.delete_env(:loopyard, :sign_in_command)
      SignIn.cancel()
    end)

    target = {:account, ctx.a.id}
    assert :ok = SignIn.start(target)
    assert {:error, _} = SignIn.code({:new, ""}, "stale")
    assert :ok = SignIn.cancel({:account, ctx.b.id})
    assert SignIn.state().target == target
    assert :ok = SignIn.cancel(target)
    assert SignIn.state().phase == :idle
  end

  test "a new agent uses the chosen provider and rejects a model from a stale form", ctx do
    conn = Loopyard.TestSession.conn(build_conn())
    {:ok, fixture} = Accounts.connect("fixture", "", "fixture-token")
    on_exit(fn -> Accounts.remove(fixture.id) end)
    {:ok, inference, _} = live(conn, "/inference")
    assert has_element?(inference, ~s([data-provider="Local"] h3), "Fixture")
    refute has_element?(inference, ~s([data-provider="Local"] img))
    {:ok, view, _} = live(conn, "/agents/new")

    fields = %{
      "account_id" => fixture.id,
      "model" => "opus",
      "machine_id" => ctx.machine.id,
      "folder" => System.tmp_dir!()
    }

    render_change(view, "change", %{"agent" => fields})
    assert has_element?(view, ~s(input[name="agent[model]"][value="fixture-model"][checked]))
    refute has_element?(view, ~s(input[name="agent[model]"][value="opus"]))
    render_submit(view, "create", %{"agent" => fields})
    assert render(view) =~ "The model choices changed"
    assert has_element?(view, ~s(input[name="agent[model]"][value="fixture-model"][checked]))
  end

  test "a third provider runs through the runner and chat with no optional features", ctx do
    conn = Loopyard.TestSession.conn(build_conn())
    {:ok, fixture} = Accounts.connect("fixture", "", "fixture-token")
    on_exit(fn -> Accounts.remove(fixture.id) end)
    assert Accounts.signed_in?(fixture)
    refute Accounts.priced?(fixture)
    refute Loopyard.Installs.valid?("fixture")
    {:ok, chooser, _} = live(conn, "/accounts/new")
    refute has_element?(chooser, "#provider-fixture")
    {:ok, account, _} = live(conn, "/accounts/#{fixture.id}")
    refute has_element?(account, "[phx-click=sign_in]")
    %{id: id} = agent(ctx, %{"account_id" => fixture.id})
    {:ok, chat, _} = live(conn, "/agents/#{id}")
    {:ok, sheet, _} = live(conn, "/agents/#{id}/model")
    assert has_element?(chat, "#using-menu", "Fixture Model")
    refute has_element?(sheet, "[aria-label=Effort]")
    :ok = Agents.send_message(id, "Hello")
    eventually(fn -> phase(id) == :ready and "Fixture answered" in said(id) end)
    assert %{features: [], provider: "fixture", token: token} = Agents.summary(id).session
    assert {:error, _} = Agents.set_effort(id, "high")
    assert {:error, _} = Agents.change_setting(id, token, :model, "opus")
    :ok = Agents.send_message(id, "unsupported question")
    eventually(fn -> phase(id) == :ready and "Question declined" in said(id) end)
    refute has_element?(chat, "#asks")
    assert :ok = Agents.move(id, ctx.a.id)
    eventually(fn -> has_element?(sheet, "[aria-label='Claude model']") end)
    refute has_element?(sheet, "button", "Fixture Model")
    assert {:error, _} = Agents.change_setting(id, token, :model, "fixture-model")
    eventually(fn -> render(chat) =~ "Fixture answered" end)
  end
end
