defmodule LoopyardRunner.AntigravityAcpTest do
  use ExUnit.Case, async: true

  alias LoopyardRunner.Acp.{Antigravity, Translate}

  # `agy acp` 1.6.5 against a stand-in for Gemini's API: a plain turn, one
  # with a command that is asked about, then a new process resuming.
  @fixture Path.expand("fixtures/acp/antigravity.jsonl", __DIR__)

  defp said do
    for line <- File.stream!(@fixture), %{"from" => m} <- [JSON.decode!(line)], do: m
  end

  defp answer(id), do: Enum.find(said(), &(&1["id"] == id and not is_map_key(&1, "method")))
  defp loopyard(out), do: for({:loopyard, m} <- out, do: m)
  defp agent(out), do: for({:agent, m} <- out, do: m)
  defp reply(%{"id" => id}, result), do: %{"jsonrpc" => "2.0", "id" => id, "result" => result}

  defp started(opts \\ %{}) do
    opts = Map.merge(%{cwd: "/work", brief: "Be brief.", antigravity_account: "a1"}, opts)
    {t, [{:agent, init}]} = Translate.start(opts)
    {t, [{:agent, auth}]} = Translate.from_agent(t, reply(init, answer(1)["result"]))
    {t, [{:agent, open}]} = Translate.from_agent(t, reply(auth, %{}))
    {t, auth, open}
  end

  defp open(opts \\ %{}) do
    {t, _, open} = started(opts)
    Translate.from_agent(t, reply(open, answer(3)["result"]))
  end

  defp prompted do
    {t, _} = open()
    message = %{"type" => "user", "message" => %{"content" => "go"}}
    {t, [{:agent, prompt}]} = Translate.from_loopyard(t, message)
    {t, prompt}
  end

  test "it is told which sign-in to use, then opens with the brief where it reads it" do
    {_, auth, open} = started()
    assert %{"method" => "authenticate", "params" => %{"methodId" => "gemini-api-key"}} = auth
    assert %{"method" => "session/new", "params" => params} = open
    assert params["_meta"] == %{"antigravity" => %{"systemPrompt" => %{"append" => "Be brief."}}}
    refute Map.has_key?(params, "systemPrompt")
    refute Map.has_key?(params, "configOptions")
  end

  test "a refused sign-in ends as an account that could not sign in" do
    {t, [{:agent, init}]} = Translate.start(%{cwd: "/work", antigravity_account: "a1"})
    {t, [{:agent, auth}]} = Translate.from_agent(t, reply(init, answer(1)["result"]))
    refused = %{"id" => auth["id"], "error" => %{"code" => -32000, "message" => "no"}}
    assert {_, [{:exit, 77, _}]} = Translate.from_agent(t, refused)
  end

  test "the model and thinking asked for are set before the session is said to be there" do
    {t, out} = open(%{model: "gemini-4-carbon", effort: "low"})
    assert loopyard(out) == []

    assert [%{"params" => %{"configId" => "model", "value" => "gemini-4-carbon"}} = model] =
             agent(out)

    # One it does not have is let go; the next is still asked for.
    {t, out} =
      Translate.from_agent(t, %{"id" => model["id"], "error" => %{"code" => 1, "message" => "x"}})

    assert [%{"params" => %{"configId" => "thought_level", "value" => "low"}} = effort] =
             agent(out)

    {_, out} = Translate.from_agent(t, reply(effort, answer(4)["result"]))
    assert [%{"subtype" => "init", "model" => "gemini-4-neon"} = init] = loopyard(out)
    assert init["capabilities"]["effort"] == "low"
    assert init["capabilities"]["efforts"] == ~w(low medium high xhigh)
    assert is_binary(init["session_id"])
  end

  test "thinking is changed under its own name for it" do
    {t, _} = open()

    {_, out} =
      Translate.from_loopyard(t, %{
        "type" => "control_request",
        "request_id" => "r",
        "request" => %{
          "subtype" => "apply_flag_settings",
          "settings" => %{"effortLevel" => "medium"}
        }
      })

    assert [%{"params" => %{"configId" => "thought_level", "value" => "medium"}}] = agent(out)
  end

  test "the recorded command is asked about, run once and read, and the turn is counted once" do
    {t, prompt} = prompted()

    lines =
      said()
      |> Enum.drop_while(&(&1["id"] != 5 or is_map_key(&1, "method")))
      |> Enum.drop(1)
      |> Enum.take_while(&(&1["id"] != 6 or is_map_key(&1, "method")))

    # The recording's session is the one opened here (`answer(3)`).
    {t, out} =
      Enum.reduce(lines, {t, []}, fn m, {t, out} ->
        {t, more} = Translate.from_agent(t, m)
        {t, out ++ more}
      end)

    {_, last} = Translate.from_agent(t, reply(prompt, answer(6)["result"]))
    frames = loopyard(out ++ last)

    assert [%{"request" => ask}] = Enum.filter(frames, &(&1["type"] == "control_request"))
    assert ask["tool_name"] == "Bash"
    assert ask["input"]["command"] == "echo hello > made.txt; echo said"

    assert [text] =
             for(
               %{"type" => "user", "message" => %{"content" => [%{"content" => c}]}} <- frames,
               do: c
             )

    assert text =~ "said"
    assert length(String.split(text, "Command output")) == 2

    result = List.last(frames)
    assert %{"type" => "result", "is_error" => false} = result
    # Thinking (20) is in the output (80) already.
    assert result["usage"]["output_tokens"] == 80
  end

  test "a turn that failed is a failure, not a reply" do
    {t, prompt} = prompted()

    text =
      "\n⚠ agent executor error: generating and executing: Error 400, Message: API key not valid. " <>
        "Please pass a valid API key., Status: INVALID_ARGUMENT, Details: [map[reason:API_KEY_INVALID]]\n"

    chunk = %{
      "method" => "session/update",
      "params" => %{
        "sessionId" => t.session,
        "update" => %{
          "sessionUpdate" => "agent_message_chunk",
          "content" => %{"type" => "text", "text" => text}
        }
      }
    }

    assert {t, []} = Translate.from_agent(t, chunk)
    {t, out} = Translate.from_agent(t, reply(prompt, %{"stopReason" => "end_turn"}))
    assert [%{"is_error" => true, "result" => said}] = loopyard(out)
    assert said == "Google did not accept this account's API key."

    # The next turn is not marked by it.
    {t, [{:agent, prompt}]} =
      Translate.from_loopyard(t, %{"type" => "user", "message" => %{"content" => "again"}})

    {_, out} = Translate.from_agent(t, reply(prompt, %{"stopReason" => "end_turn"}))
    assert [%{"is_error" => false}] = loopyard(out)
  end

  test "each account has a private folder, and only an id names one" do
    dir = Path.join(System.tmp_dir!(), "agy-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(dir) end)
    opts = %{home: dir, antigravity_account: "a1"}
    assert {:ok, [], env, ["acp" | args]} = Antigravity.Launch.configure(opts, [])
    assert {~c"AGY_CLI_DISABLE_AUTO_UPDATE", ~c"1"} in env
    home = List.last(args)
    assert Bitwise.band(File.stat!(home).mode, 0o777) == 0o700
    assert {:error, _} = Antigravity.Launch.configure(%{opts | antigravity_account: "../a1"}, [])
  end
end
