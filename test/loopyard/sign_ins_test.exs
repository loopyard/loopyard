defmodule Loopyard.SignInsTest do
  @moduledoc """
  One sign-in for each account on every machine: a real server, runner and
  ACP bridge, with stand-ins for Codex and for what OpenAI answers.
  """
  use Loopyard.Case, async: false

  alias Loopyard.{Accounts, Machines, SignIns}
  alias Loopyard.Codex.Credentials
  import LoopyardWeb.UI.Look, only: [status_words: 1]

  setup ctx do
    Application.put_env(
      :loopyard,
      :codex_cmd,
      Path.expand("../support/fake_codex_renews", __DIR__)
    )

    on_exit(fn -> Application.delete_env(:loopyard, :codex_cmd) end)

    code =
      ~s/[state, script | rest] = System.argv(); / <>
        ~s/Application.put_env(:loopyard_runner, :state_dir, state); / <>
        ~s/flags = Enum.take_while(rest, & &1 != "--"); / <>
        ~s/System.halt(LoopyardRunner.Acp.main(flags ++ ["--", "\/bin\/sh", script]))/

    bridge = %{
      "command" => System.find_executable("elixir"),
      "args" => [
        "--erl",
        "+S 2:2",
        "-pa",
        Application.app_dir(:loopyard_runner, "ebin"),
        "-e",
        code,
        "--",
        LoopyardRunner.state_dir(),
        Path.expand("../support/fake_codex_account", __DIR__)
      ],
      "sign_ins" => true
    }

    Machines.learned(ctx.machine.id, &Map.put(&1, "acp", bridge))
    eventually(fn -> Machines.facts(ctx.machine.id)["acp"] == bridge end)
    :ok
  end

  defp ago(days),
    do: DateTime.utc_now() |> DateTime.add(-days * 86_400) |> DateTime.to_iso8601()

  # `works` until the given days from now, renewed that many ago.
  defp sign_in(renews, access, renewed_days_ago) do
    Jason.encode!(%{
      "auth_mode" => "chatgpt",
      "tokens" => %{
        "account_id" => "chatgpt-1",
        "access_token" => access,
        "refresh_token" => renews
      },
      "last_refresh" => ago(renewed_days_ago)
    })
  end

  defp account(credential) do
    {:ok, account} = Accounts.add_codex("ChatGPT", credential)
    on_exit(fn -> Accounts.remove(account.id) end)
    account
  end

  defp ours(id), do: with({:ok, text} <- Accounts.token(id), do: Jason.decode!(text)["tokens"])

  defp home(id), do: Path.join([LoopyardRunner.state_dir(), "codex", id, "auth.json"])

  defp there(id) do
    case File.read(home(id)) do
      {:ok, text} -> Jason.decode!(text)["tokens"]
      _ -> nil
    end
  end

  defp words(id), do: status_words(Agents.view(id).status)
  defp settled, do: :sys.get_state(SignIns)

  test "a sign-in that ended is renewed once, here, and the agent goes on by itself", ctx do
    account = account(sign_in("good", "ended", 12))
    agent = agent(ctx, %{"account_id" => account.id})
    :ok = Agents.send_message(agent.id, "hello")

    eventually(fn -> "Ready to help." in said(agent.id) end, "the answer", 1500)

    assert %{"access_token" => "works, renewed", "refresh_token" => "good, the next"} =
             ours(account.id)

    # The machine has the same one, without what renews it.
    assert %{"access_token" => "works, renewed", "refresh_token" => ""} = there(account.id)
    refute Accounts.refused?(Accounts.get(account.id))
    refute File.exists?(Loopyard.path(["accounts", account.id <> ".renewing"]))
    assert {_, :good} = words(agent.id)
  end

  test "refused by OpenAI, every agent on it says so; signed in once, the stopped one goes on",
       ctx do
    account = account(sign_in("used", "ended", 12))
    stopped = agent(ctx, %{"account_id" => account.id})
    idle = agent(ctx, %{"account_id" => account.id})
    other = agent(ctx)
    :ok = Agents.send_message(stopped.id, "hello")

    eventually(fn -> words(stopped.id) == {"Can't sign in", :bad} end, "the badge", 1500)
    eventually(fn -> words(idle.id) == {"Can't sign in", :bad} end)
    assert {"Idle", _} = words(other.id)
    assert Accounts.get(account.id).check["error"] == "OpenAI no longer accepts this sign-in."
    assert said(stopped.id) == []

    {:ok, _} = Accounts.renew_codex(account.id, sign_in("good", "works", 0))
    eventually(fn -> "Ready to help." in said(stopped.id) end, "the answer", 1500)
    eventually(fn -> words(idle.id) == {"Idle", :quiet} end)
    assert said(idle.id) == []
    assert %{"access_token" => "works", "refresh_token" => ""} = there(account.id)
  end

  test "OpenAI out of reach turns nothing red", ctx do
    account = account(sign_in("no answer", "ended", 12))
    agent = agent(ctx, %{"account_id" => account.id})
    :ok = Agents.send_message(agent.id, "hello")
    eventually(fn -> Enum.any?(items(agent.id, :note), & &1[:sign_in]) end, "the note", 1500)
    eventually(fn -> settled().asking == %{} and settled().told[account.id] == nil end, "it", 600)
    refute Accounts.refused?(Accounts.get(account.id))
    assert ours(account.id)["refresh_token"] == "no answer"
  end

  test "a machine's own newer sign-in is taken, and it keeps none that renews", ctx do
    account = account(sign_in("used", "ended", 12))
    agent(ctx, %{"account_id" => account.id})
    File.mkdir_p!(Path.dirname(home(account.id)))
    File.write!(home(account.id), sign_in("good, from the machine", "works, there", 2))

    SignIns.attached(ctx.machine.id)
    eventually(fn -> ours(account.id)["access_token"] == "works, there" end)
    assert ours(account.id)["refresh_token"] == "good, from the machine"
    eventually(fn -> there(account.id)["refresh_token"] == "" end)
    assert there(account.id)["access_token"] == "works, there"
    assert Bitwise.band(File.stat!(home(account.id)).mode, 0o077) == 0
  end

  test "one offered in the place of one that works is not taken", ctx do
    account = account(sign_in("good", "works", 5))
    agent(ctx, %{"account_id" => account.id})
    SignIns.offered(ctx.machine.id, "codex", account.id, sign_in("theirs", "theirs", 1))
    settled()
    assert ours(account.id)["access_token"] == "works"
  end

  test "one offered by a machine with no agent on the account is not taken", ctx do
    account = account(sign_in("good", "works", 5))
    SignIns.offered(ctx.machine.id, "codex", account.id, sign_in("good", "theirs", 1))
    settled()
    assert ours(account.id)["access_token"] == "works"
  end

  test "it is renewed days before it ends, and only then", ctx do
    fresh = account(sign_in("good", "works", 5))
    due = account(sign_in("good", "works", 9))
    agent(ctx, %{"account_id" => due.id})
    SignIns.look()
    eventually(fn -> ours(due.id)["access_token"] == "works, renewed" end, "it", 600)
    eventually(fn -> there(due.id)["access_token"] == "works, renewed" end)
    assert ours(fresh.id)["access_token"] == "works"
  end

  test "no longer renewed but not ended yet: said on the account, and nothing is red", ctx do
    account = account(sign_in("used", "works", 9))
    agent = agent(ctx, %{"account_id" => account.id})
    SignIns.look()
    eventually(fn -> Accounts.ending?(Accounts.get(account.id)) end, "it", 600)
    assert Accounts.get(account.id).check["error"] =~ "unless you sign in again"
    assert {"Idle", _} = words(agent.id)
  end

  test "none is renewed while a machine here cannot be given it", ctx do
    account = account(sign_in("good", "works", 9))
    agent(ctx, %{"account_id" => account.id})
    Machines.learned(ctx.machine.id, &put_in(&1["acp"]["sign_ins"], nil))
    eventually(fn -> Machines.facts(ctx.machine.id)["acp"]["sign_ins"] == nil end)
    SignIns.look()
    assert settled().asking == %{}
    assert ours(account.id)["access_token"] == "works"
  end

  test "an account removed leaves no sign-in on a machine", ctx do
    account = account(sign_in("good", "works", 1))
    agent = agent(ctx, %{"account_id" => account.id})
    SignIns.attached(ctx.machine.id)
    eventually(fn -> there(account.id)["access_token"] == "works" end)
    Agents.archive(agent.id)
    Accounts.remove(account.id)
    eventually(fn -> not File.exists?(home(account.id)) end)
  end

  test "an answer on an account said to be refused takes that back", ctx do
    Accounts.refuse(ctx.a.id, "Anthropic no longer accepts this sign-in.")
    agent = agent(ctx)
    eventually(fn -> words(agent.id) == {"Can't sign in", :bad} end)
    :ok = Agents.send_message(agent.id, "hello")
    eventually(fn -> said(agent.id) != [] and phase(agent.id) == :ready end, "the answer", 800)
    eventually(fn -> words(agent.id) != {"Can't sign in", :bad} end)
    refute Accounts.refused?(Accounts.get(ctx.a.id))
  end

  test "a renewed sign-in is kept though it does not say when it was renewed" do
    old = sign_in("once", "works", 9)
    new = old |> Jason.decode!() |> put_in(["tokens", "refresh_token"], "next") |> Jason.encode!()
    assert Credentials.replaces?(new, old)
    refute Credentials.replaces?(old, old)
    refute Credentials.replaces?(sign_in("before", "works", 12), old)
  end

  test "what a machine is given: a key as it is, a sign-in without its renewal token" do
    assert %{"OPENAI_API_KEY" => "sk-x"} = Jason.decode!(Credentials.for_machine("sk-x"))
    given = Credentials.for_machine(sign_in("secret", "works", 1))
    refute given =~ "secret"
    assert given =~ "works"
  end
end
