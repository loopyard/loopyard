defmodule LoopyardRunner.Acp.Antigravity do
  @moduledoc """
  Where Google's Antigravity CLI (`agy acp`) differs from what
  `LoopyardRunner.Acp.Translate` learned from Codex. Recorded from 1.6.5
  (test/fixtures/acp/antigravity.jsonl, against a stand-in for Gemini's API):

  - It opens no session until told which sign-in to use (`authenticate`),
    also when the key is in its environment.
  - The brief goes in `_meta.antigravity.systemPrompt.append`.
  - `configOptions` in `session/new` are ignored, without a word: what was
    asked for is set once the session is open.
  - Thinking is the option `thought_level`. It is `reasoning_effort` from
    here on, and is named back on the way out.
  - Output tokens have the thinking in them already.
  - A turn that failed (a refused key, no quota) ends as one that went
    well, with the failure as text.
  """

  @doc "The environment and arguments that keep an account to a folder of its own."
  def configure(account, state_dir) do
    if account =~ ~r/\A[A-Za-z0-9_-]+\z/ do
      home = Path.join([state_dir, "antigravity", account])
      File.mkdir_p!(home)
      File.chmod!(home, 0o700)

      # Loopyard names the version every node runs; it does not update itself.
      # GOOGLE_API_KEY, from the machine, would be used before the account's.
      {:ok, [{~c"AGY_CLI_DISABLE_AUTO_UPDATE", ~c"1"}, {~c"GOOGLE_API_KEY", false}],
       ["acp", "--disable-telemetry", "--gemini-dir", home]}
    else
      {:error, "--antigravity-account takes an account id"}
    end
  end

  def on?(t), do: is_binary(t.opts[:antigravity_account])

  def session_params(params, brief) do
    params = Map.drop(params, ["systemPrompt", "configOptions"])

    if is_binary(brief) and brief != "",
      do: Map.put(params, "_meta", %{"antigravity" => %{"systemPrompt" => %{"append" => brief}}}),
      else: params
  end

  @doc "Its options under the names the rest of the bridge uses."
  def options(options) when is_list(options) do
    Enum.map(options, fn
      %{"id" => "thought_level"} = o -> %{o | "id" => "reasoning_effort"}
      o -> o
    end)
  end

  def options(other), do: other

  def wire_id("reasoning_effort"), do: "thought_level"
  def wire_id(id), do: id

  def usage(%{} = u), do: Map.delete(u, "thoughtTokens")
  def usage(other), do: other

  @doc "What went wrong, when a piece of text is it saying that the turn failed."
  def failure(%{"content" => %{"type" => "text", "text" => text}}) when is_binary(text) do
    case Regex.run(~r/\A\s*⚠ agent executor error:\s*(.+)/su, text) do
      [_, why] -> plain(why)
      _ -> nil
    end
  end

  def failure(_), do: nil

  defp plain(why) do
    cond do
      why =~ "API_KEY_INVALID" ->
        "Google did not accept this account's API key."

      why =~ "RESOURCE_EXHAUSTED" ->
        "Google says this account is out of quota for now."

      true ->
        case Regex.run(~r/Message: (.+?), Status:/s, why) do
          [_, text] -> "Google answered: " <> String.slice(text, 0, 400)
          _ -> String.slice(String.trim(why), 0, 400)
        end
    end
  end
end
