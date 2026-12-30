defmodule Loopyard.CodexTest do
  use ExUnit.Case, async: false

  alias Loopyard.{Accounts, Agent, Codex}

  @acp %{
    "command" => "/usr/local/bin/loopyard",
    "args" => ["runner", "acp", "--home", "/h/.loopyard-runner"],
    "env" => %{},
    "agents" => %{
      "codex-acp" => "/h/.loopyard-runner/tools/codex-acp/node_modules/.bin/codex-acp"
    }
  }

  @mcp %{"command" => "/usr/local/bin/loopyard", "args" => ["runner", "mcp"], "env" => %{}}

  defp agent(fields \\ %{}),
    do: struct(%Agent{id: "ag1", name: "a", folder: "~/code", account_id: "acc1"}, fields)

  # A ChatGPT sign-in as `codex login` keeps it, its id token naming who.
  defp signin(email) do
    claims = Base.url_encode64(Jason.encode!(%{"email" => email}), padding: false)

    Jason.encode!(%{
      "auth_mode" => "chatgpt",
      "tokens" => %{
        "id_token" => "h.#{claims}.s",
        "access_token" => "at",
        "refresh_token" => "rt",
        "account_id" => "acct"
      },
      "last_refresh" => "2026-12-15T00:00:00Z"
    })
  end

  describe "start_spec" do
    test "runs the machine's ACP bridge with its own codex-acp, in the agent's folder" do
      spec =
        Codex.start_spec(
          agent(),
          "sk-proj-0123456789abcdefghijkl",
          "/h",
          @acp,
          {@mcp, "ag1.1"},
          nil
        )

      assert spec.cmd == "/usr/local/bin/loopyard"
      assert spec.cwd == "/h/code"
      {flags, ["--", program]} = Enum.split_while(spec.args, &(&1 != "--"))
      # The bridge finds (or installs) the version asked for, else the newest.
      assert program == "codex-acp"
      brief = Enum.at(flags, Enum.find_index(flags, &(&1 == "--brief")) + 1)
      assert brief =~ "call view_image"
      assert brief =~ "Do not start a viewer to share screenshots"
      refute brief =~ "Read that file"
      assert ["runner", "acp", "--home", _ | _] = flags
      assert "--codex-account" in flags and "acc1" in flags
      assert Enum.at(flags, Enum.find_index(flags, &(&1 == "--cwd")) + 1) == "/h/code"

      # The Loopyard tools, as an ACP MCP server for this process.
      mcp = Jason.decode!(Enum.at(flags, Enum.find_index(flags, &(&1 == "--mcp")) + 1))
      assert [%{"name" => "loopyard", "args" => ["runner", "mcp", "--agent", "ag1.1"]}] = mcp
    end

    test "the credential rides in the environment alone, as Codex's auth.json" do
      key = "sk-proj-0123456789abcdefghijkl"
      spec = Codex.start_spec(agent(), key, "/h", @acp, {nil, "ag1.1"}, nil)
      refute Enum.any?(spec.args, &String.contains?(&1, key))
      assert %{"OPENAI_API_KEY" => ^key} = Jason.decode!(spec.env["LOOPYARD_CODEX_AUTH"])

      json = signin("person@example.com")

      # As it is, but for what renews it: that is the server's alone.
      given = Codex.start_spec(agent(), json, "/h", @acp, {nil, "p"}, nil)
      given = Jason.decode!(given.env["LOOPYARD_CODEX_AUTH"])
      assert given == put_in(Jason.decode!(json)["tokens"]["refresh_token"], "")
    end

    test "goes on from its session, with the model and effort set" do
      spec =
        Codex.start_spec(
          agent(%{session_id: "s1", model: "gpt-6.2-sol", effort: "high"}),
          "sk-proj-0123456789abcdefghijkl",
          "/h",
          @acp,
          {nil, "p"},
          nil
        )

      args = Enum.join(spec.args, " ")
      assert args =~ "--resume s1"
      assert args =~ "--model gpt-6.2-sol"
      assert args =~ "--effort high"
    end

    test "asks for the pinned version when agents are pinned, else none" do
      key = "sk-proj-0123456789abcdefghijkl"
      pinned = Codex.start_spec(agent(), key, "/h", @acp, {nil, "p"}, nil, "2.16.0")
      assert Enum.join(pinned.args, " ") =~ "--agent-version 2.16.0 "
      rolling = Codex.start_spec(agent(), key, "/h", @acp, {nil, "p"}, nil)
      refute Enum.join(rolling.args, " ") =~ "--agent-version"
    end

    test "a machine whose runner has no bridge cannot start one" do
      assert Codex.start_spec(
               agent(),
               "sk-proj-0123456789abcdefghijkl",
               "/h",
               nil,
               {nil, "p"},
               nil
             ) == nil
    end
  end

  describe "Codex accounts" do
    test "a ChatGPT sign-in is kept as given, and named for whose it is" do
      {:ok, account} = Accounts.add_codex("", signin("person@example.com"))
      on_exit(fn -> Accounts.remove(account.id) end)

      assert account.kind == "codex"
      assert Accounts.codex?(account)
      assert account.name =~ ~r/^Codex/
      assert account.login == "person@example.com"
      assert {:ok, signin("person@example.com")} == Accounts.token(account.id)
      # Codex's limits are not asked of Anthropic.
      assert :ok = Accounts.check(account.id)
    end

    test "an OpenAI API key is a credential too" do
      {:ok, account} = Accounts.add_codex("Work", "sk-proj-0123456789abcdefghijkl")
      on_exit(fn -> Accounts.remove(account.id) end)
      assert account.name == "Work"
    end

    test "anything else is turned away" do
      assert {:error, _} = Accounts.add_codex("", "hello")
      assert {:error, _} = Accounts.add_codex("", ~s({"tokens": {}}))
    end

    test "a Claude account is not one" do
      {:ok, claude} = Accounts.add("", "sk-ant-oat01-" <> String.duplicate("x", 40))
      on_exit(fn -> Accounts.remove(claude.id) end)
      refute Accounts.codex?(claude)
    end
  end
end
