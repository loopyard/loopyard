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

  # Handing something to another session (SendMessage) always stops for the
  # person: it shows them what goes and to whom, and nothing is sent until
  # they say so. An `ask` rule holds in every permission mode, bypass too.
  # The rule cannot tell whom a message is for, so it also stops an agent
  # talking to the sub-agents it started itself: `own?/1` tells those apart,
  # and they are answered without the person.
  @base ~w(-p --input-format stream-json --output-format stream-json --verbose
           --include-partial-messages --forward-subagent-text --permission-prompt-tool stdio
           --settings {"permissions":{"ask":["SendMessage"]}})

  # Appended to Claude's own system prompt. The one thing it must know is that
  # nobody is looking at a terminal.
  @brief """
  You are being run through Loopyard. The person reads this conversation as a \
  chat, often on a phone, and cannot see your screen or terminal. When something \
  visual matters (an app window, a simulator, a web page, a chart), save a \
  screenshot to a file and Read that file: an image you Read is shown to them \
  inline in the chat. Keep them posted in short messages. Write deletions \
  Claude Code can check, or it stops to ask about them: rm only literal absolute paths (rm -rf /tmp/shots, not rm -rf $DIR \
  or rm -f $D/*.png, and never in the same command as a cd); where a variable \
  is needed, write "${DIR:?}".\
  """

  # Said too when the runner gives the agent its Loopyard tools.
  @ports_brief " If you start a dev server or anything else that listens on a port, \
  register it with Loopyard's open_port tool so the person can open it. To change this \
  agent in Loopyard (its name, model, effort, group, account), use do_action (list_actions \
  lists them); never change Loopyard's files or server another way. Before anything \
  outside Loopyard that reaches other people or cannot be undone (a deploy, a push, \
  publishing, deleting), ask with Loopyard's confirm tool and do it only if approved. \
  Both wait until the person answers. Before something heavy (a large build or \
  download, a long test run, sub-agents), Loopyard's health tool says how the \
  machines and accounts you share are doing. If a message seems meant for another \
  agent, list_agents names them; ask the person which they meant."

  # Said too when the runner keeps what the person attaches.
  defp files_brief(dir),
    do:
      " Every file the person attaches to a message is also saved on this machine in " <>
        dir <>
        ", and the message says under which name. Look there when they " <>
        "mean a file from an earlier message, or when you need one as a file."

  # Allowed without Claude Code's own prompt: do_action and confirm are the
  # person's approval already, shown by Loopyard.
  @tools ~w(mcp__loopyard__open_port mcp__loopyard__close_port mcp__loopyard__list_ports
            mcp__loopyard__list_actions mcp__loopyard__do_action mcp__loopyard__confirm
            mcp__loopyard__health mcp__loopyard__list_agents)

  # How long Claude Code lets one Loopyard tool call run: do_action and
  # confirm wait for the person, who may be away for hours. Both of its
  # limits: the call's whole time (MCP_TOOL_TIMEOUT) and how long it may
  # say nothing (CLAUDE_CODE_MCP_TOOL_IDLE_TIMEOUT, 30 minutes unless set),
  # which ended a confirm still waiting on the person after half an hour.
  @tool_wait_ms 24 * 60 * 60 * 1000

  @doc """
  What a runner needs to start an agent: the program, its arguments, the
  folder and the environment. The token is passed in the environment and
  nowhere else. `home` is the machine's home directory, for a folder given as
  `~/...`.

  `tools` is how that machine's runner starts its Loopyard tools (its "mcp"
  fact) and the name of the process they are for, or nil for a runner that
  has none. Given, Claude is handed them as an MCP server named `loopyard`
  (`--mcp-config`, as JSON) and allowed to use them without asking.
  """
  def start_spec(%Agent{} = agent, token, home \\ nil, tools \\ nil, files \\ nil)
      when is_binary(token) do
    {tool_args, brief} =
      case mcp_config(tools) do
        nil ->
          {[], @brief}

        config ->
          {["--mcp-config=" <> config, "--allowedTools=" <> Enum.join(@tools, ",")],
           @brief <> @ports_brief}
      end

    brief = if files, do: brief <> files_brief(files), else: brief

    %{
      cmd: Application.get_env(:loopyard, :claude_cmd, "claude"),
      args:
        @base ++
          named(agent) ++
          resume(agent) ++
          model(agent) ++
          effort(agent) ++ tool_args ++ files_args(files) ++ ["--append-system-prompt", brief],
      cwd: expand(agent.folder, home),
      env: %{
        "CLAUDE_CODE_OAUTH_TOKEN" => token,
        "MCP_TOOL_TIMEOUT" => Integer.to_string(@tool_wait_ms),
        "CLAUDE_CODE_MCP_TOOL_IDLE_TIMEOUT" => Integer.to_string(@tool_wait_ms)
      }
    }
  end

  @doc """
  What any agent Loopyard runs is told on top of its own system prompt:
  that the person reads a chat, the Loopyard tools when it has them
  (`tools?`), and where attached files are kept (`files`). `rm_note?` adds
  how to write a deletion Claude Code can check, which only Claude needs.
  """
  def brief(tools?, files, rm_note? \\ false) do
    base = if rm_note?, do: @brief, else: String.replace(@brief, ~r/ Write deletions.*\z/s, "")
    base = if tools?, do: base <> @ports_brief, else: base
    if files, do: base <> files_brief(files), else: base
  end

  defp named(%Agent{} = agent), do: ["--name", session_name(agent)]

  @doc """
  What an agent's Claude session is called on its machine: the agent's name,
  so another agent finds it under the name the person knows (ListAgents),
  then its id in brackets. The id is what holds: it is this agent's alone on
  any Loopyard on the machine, and the same after a restart or a new name,
  so a message addressed to it reaches this agent and no other.
  """
  def session_name(%Agent{id: id, name: name}) when is_binary(name) and name != "",
    do: "#{name} (#{id})"

  def session_name(%Agent{id: id}), do: "(#{id})"

  @doc """
  The agent id in what a message was addressed to (`session_name/1`, with
  or without the `[ref]` Claude Code adds to tell two sessions apart), or
  nil when it is not addressed that way.
  """
  def addressed(to) when is_binary(to) do
    case Regex.run(~r/\(([a-z0-9]+)\)(?: \[[0-9a-f]+\])?\z/, to) do
      [_, id] -> id
      _ -> nil
    end
  end

  def addressed(_to), do: nil

  # The folder of attached files is one Claude may read without asking.
  defp files_args(nil), do: []
  defp files_args(dir), do: ["--add-dir", dir]

  @doc """
  The `--mcp-config` JSON for the runner's Loopyard tools, or nil when the
  runner said nothing usable. The shape is Claude Code's own
  (`{"mcpServers": {name: {"type": "stdio", "command", "args", "env"}}}`),
  checked against CLI 2.1.329, which connected to it.
  """
  def mcp_config({%{"command" => command, "args" => args} = mcp, proc})
      when is_binary(command) and is_list(args) and is_binary(proc) do
    env = mcp["env"] || %{}

    if Enum.all?(args, &is_binary/1) and is_map(env) and
         Enum.all?(env, fn {k, v} -> is_binary(k) and is_binary(v) end) do
      Jason.encode!(%{
        "mcpServers" => %{
          "loopyard" => %{
            "type" => "stdio",
            "command" => command,
            "args" => args ++ ["--agent", proc],
            "env" => env
          }
        }
      })
    end
  end

  def mcp_config(_), do: nil

  # After a rewind: the session as it was up to that message, as a new
  # session of its own (`--fork-session`), so the one it came from is kept.
  defp resume(%Agent{session_id: id, resume_at: at})
       when is_binary(id) and id != "" and is_binary(at) and at != "",
       do: ["--resume", id, "--resume-session-at", at, "--fork-session"]

  defp resume(%Agent{session_id: id}) when is_binary(id) and id != "", do: ["--resume", id]
  defp resume(_), do: []

  defp model(%Agent{model: model}) when is_binary(model) and model != "", do: ["--model", model]
  defp model(_), do: []

  defp effort(%Agent{effort: effort}) when is_binary(effort), do: ["--effort", effort]
  defp effort(_), do: []

  @doc "A folder as the machine sees it: `~` is that machine's home."
  def expand("~", home) when is_binary(home), do: home
  def expand("~/" <> rest, home) when is_binary(home), do: Path.join(home, rest)
  def expand(folder, _home), do: folder

  @doc """
  A message from the person. `files` are what `Loopyard.Attachments.fit/3`
  gives: a picture (`%{media_type:, data:}`, base64), a PDF (the same with a
  `name`), or a file of text (`%{text:, name:}`). `saved` is where each was
  kept on the agent's machine, in the same order (`Loopyard.Uploads`), said
  to Claude after them. A file that is only saved (`%{file: bytes}`) is in
  the message by its path alone; it comes after the others.
  """
  def user(text, files \\ [], saved \\ []) do
    blocks =
      for file <- files, not Loopyard.Attachments.saved_only?(file) do
        case file do
          %{text: body, name: name} ->
            %{
              "type" => "document",
              "title" => name,
              "source" => %{"type" => "text", "media_type" => "text/plain", "data" => body}
            }

          %{media_type: "application/pdf" = type, data: data} ->
            %{
              "type" => "document",
              "title" => file[:name] || "document.pdf",
              "source" => %{"type" => "base64", "media_type" => type, "data" => data}
            }

          %{media_type: type, data: data} ->
            %{
              "type" => "image",
              "source" => %{"type" => "base64", "media_type" => type, "data" => data}
            }
        end
      end

    text = if text == "" and blocks != [], do: [], else: [%{"type" => "text", "text" => text}]
    blocks = blocks ++ Loopyard.Uploads.note(saved)

    %{
      "type" => "user",
      "message" => %{"role" => "user", "content" => text ++ blocks},
      "parent_tool_use_id" => nil
    }
  end

  @doc """
  What Claude is told, with the next message, after a rewind (`scope` as
  `Agents.rewind_scope/2` gives it): what was taken back, and what was done
  after it that is still so, so it does not take the code to be as it last
  saw it.
  """
  def rewind_note(nil), do: nil

  def rewind_note(scope) do
    said = scope.text |> String.trim() |> String.slice(0, 120)

    files =
      case scope.files do
        [] ->
          ""

        files ->
          shown = Enum.take(files, 25)
          more = length(files) - length(shown)

          " These files were edited after that point and the edits are still on disk, so they may not be as you remember them: " <>
            Enum.join(shown, ", ") <> if(more > 0, do: " (and #{more} more).", else: ".")
      end

    commands =
      if scope.commands > 0,
        do:
          " #{scope.commands} command#{if scope.commands == 1, do: "", else: "s"} were run after it too, and what they did was not undone.",
        else: ""

    check =
      if files != "" or commands != "",
        do: " Check the current state of anything you rely on before you go on.",
        else: ""

    "Loopyard: the person rewound this conversation to just before their message \"#{said}\". " <>
      "That message and everything after it were removed, and you are continuing from here." <>
      files <> commands <> check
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

  @doc """
  Whether what the CLI asks about is a message that stays inside this agent:
  to a sub-agent it started (`"agent"`) or from one back to it (`"main"`).
  Anything else SendMessage reaches (a name, another session's socket, a kind
  not seen yet) leaves the agent, and is the person's to decide.
  """
  def own?(%{"tool_name" => "SendMessage", "input" => %{"recipient_kind" => kind}}),
    do: kind in ["agent", "main"]

  def own?(_request), do: false

  @doc "Let a tool call the CLI asked about go ahead, with this input."
  def allow(request_id, input),
    do: respond(request_id, %{"behavior" => "allow", "updatedInput" => input})

  @doc "The answer sent for a question the person left blank among others."
  def unanswered,
    do: "Not answered: use your own judgement here, or ask again if it matters."

  @doc "What Claude hears when the person answers its question with a message instead."
  def replied,
    do:
      "Replied in a message instead of picking answers. Their message follows: read it as the reply to these questions."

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

  @doc "What Claude is told when the limit it waited for has reset."
  def resume_prompt,
    do:
      "Loopyard: your plan's limit has reset, so this conversation can go on now. " <>
        "Carry on from where you stopped."

  @doc """
  What Claude is told once it is running on the other account. `how` is how the
  move found it: `:drained` (it left a note), `:cut` (stopped mid-turn, no
  note), `:refused` (its last turn was refused at the old account's limit) or
  `:between` (between turns, with work still going in the background).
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

      :refused ->
        "Loopyard: your last turn was refused because the account had reached its plan limit. " <>
          "This conversation is now on a different Claude account with room." <>
          lost <> " Answer the last message now, as you would have."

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
