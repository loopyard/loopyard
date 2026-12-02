defmodule Loopyard.Claude do
  @moduledoc """
  What Loopyard says to Claude Code: how its process is started and the lines
  written to its stdin. What Claude says back is read by
  `Loopyard.Claude.Reader`.

  The real, unmodified CLI is run in its headless mode and spoken to over
  stdio. The shapes here were taken from runs of CLI 2.1.329 (see
  docs/loopyard-v2.md and test/fixtures/claude); they are not in the public
  documentation, so treat them as version-dependent.
  """

  alias Loopyard.Agent

  @base ~w(-p --input-format stream-json --output-format stream-json --verbose
           --include-partial-messages --forward-subagent-text --permission-prompt-tool stdio)

  # Appended to Claude's own system prompt. The one thing it must know is that
  # nobody is looking at a terminal.
  @brief """
  You are being run through Loopyard. The person reads this conversation as a \
  chat, often on a phone, and cannot see your screen or terminal. When something \
  visual matters (an app window, a simulator, a web page, a chart), save a \
  screenshot to a file and Read that file: an image you Read is shown to them \
  inline in the chat. Keep them posted in short messages.\
  """

  @doc """
  What a runner needs to start an agent: the program, its arguments, the
  folder and the environment. The token is passed in the environment and
  nowhere else. `home` is the machine's home directory, for a folder given as
  `~/...`.
  """
  def start_spec(%Agent{} = agent, token, home \\ nil) when is_binary(token) do
    %{
      cmd: Application.get_env(:loopyard, :claude_cmd, "claude"),
      args: @base ++ resume(agent) ++ model(agent) ++ ["--append-system-prompt", @brief],
      cwd: expand(agent.folder, home),
      env: %{"CLAUDE_CODE_OAUTH_TOKEN" => token}
    }
  end

  defp resume(%Agent{session_id: id}) when is_binary(id) and id != "", do: ["--resume", id]
  defp resume(_), do: []

  defp model(%Agent{model: model}) when is_binary(model) and model != "", do: ["--model", model]
  defp model(_), do: []

  @doc "A folder as the machine sees it: `~` is that machine's home."
  def expand("~", home) when is_binary(home), do: home
  def expand("~/" <> rest, home) when is_binary(home), do: Path.join(home, rest)
  def expand(folder, _home), do: folder

  @doc "A message from the person. `images` are `%{media_type:, data:}` with base64 data."
  def user(text, images \\ []) do
    blocks =
      for(%{media_type: type, data: data} <- images) do
        %{
          "type" => "image",
          "source" => %{"type" => "base64", "media_type" => type, "data" => data}
        }
      end

    text = if text == "" and blocks != [], do: [], else: [%{"type" => "text", "text" => text}]

    %{
      "type" => "user",
      "message" => %{"role" => "user", "content" => text ++ blocks},
      "parent_tool_use_id" => nil
    }
  end

  @doc "A request to the CLI itself (`initialize`, `interrupt`, `set_model`, `get_context_usage`)."
  def request(subtype, fields \\ %{}) do
    id = "ly_" <> Loopyard.new_id()

    {id,
     %{
       "type" => "control_request",
       "request_id" => id,
       "request" => Map.put(fields, "subtype", subtype)
     }}
  end

  @doc "Let a tool call the CLI asked about go ahead, with this input."
  def allow(request_id, input),
    do: respond(request_id, %{"behavior" => "allow", "updatedInput" => input})

  @doc "Refuse a tool call the CLI asked about."
  def deny(request_id, message),
    do: respond(request_id, %{"behavior" => "deny", "message" => message})

  @doc "Tell the CLI a request of its own is one Loopyard does not handle."
  def unsupported(request_id) do
    %{
      "type" => "control_response",
      "response" => %{
        "subtype" => "error",
        "request_id" => request_id,
        "error" => "Loopyard does not handle this request."
      }
    }
  end

  defp respond(request_id, response) do
    %{
      "type" => "control_response",
      "response" => %{"subtype" => "success", "request_id" => request_id, "response" => response}
    }
  end

  @doc "One line for the process's stdin."
  def line(message), do: Jason.encode!(message)

  # --- prompts Loopyard itself sends around an account move ---

  def drain_prompt do
    "Loopyard: this conversation is about to continue on a different Claude account. " <>
      "Do not start anything new. In a few lines, note what you were doing, what is finished, " <>
      "and the exact next step, so the work can be picked up from this note."
  end

  @doc """
  What Claude is told once it is running on the other account. `how` is how the
  move found it: `:drained` (it left a note), `:cut` (stopped mid-turn, no
  note) or `:between` (between turns, with work still going in the background).
  """
  def continue_prompt(how, interrupted, background) do
    cut =
      case interrupted do
        [] ->
          ""

        names ->
          " These were running when it stopped and may be half done: #{Enum.join(names, ", ")}."
      end

    lost =
      case background do
        [] ->
          ""

        names ->
          " These were running in the background and were stopped before they finished: " <>
            Enum.join(names, "; ") <> ". Start them again if the work still needs them."
      end

    case how do
      :drained ->
        "Loopyard: you are now on a different Claude account; nothing else changed." <>
          cut <> lost <> " Continue from your note above."

      :cut ->
        "Loopyard: this conversation was stopped part-way and is now on a different Claude account." <>
          cut <> lost <> " Check the state of the work first, then continue."

      :between ->
        "Loopyard: this conversation is now on a different Claude account. It was between turns." <>
          lost <> " Then carry on with what you were waiting for."
    end
  end

  def rebuild_prompt(record) do
    "Loopyard: the earlier session could not be resumed directly, so this is a new session. " <>
      "What follows is Loopyard's record of the conversation so far. Read it, check the state of " <>
      "the work in this folder, and continue from where it left off.\n\n" <> record
  end
end
