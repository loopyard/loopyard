defmodule Loopyard.Claude do
  @moduledoc """
  What Loopyard says to Claude Code: how its process is started and the lines
  written to its stdin. What Claude says back is read by
  `Loopyard.Inference.Reader`.

  The real, unmodified CLI is run in its headless mode and spoken to over
  stdio. The shapes here were taken from runs of CLI 2.1.329 (see
  docs/loopyard-v2.md and test/fixtures/claude); they are not in the public
  documentation, so treat them as version-dependent.
  """

  @behaviour Loopyard.Inference.Launcher

  alias Loopyard.{Agent, Installs, Inference.Context}

  # Handing something to another session (SendMessage) always stops for the
  # person: it shows them what goes and to whom, and nothing is sent until
  # they say so. An `ask` rule holds in every permission mode, bypass too.
  # The rule cannot tell whom a message is for, so it also stops an agent
  # talking to the sub-agents it started itself: `Loopyard.Claude.Approvals.route/2` tells those apart,
  # and they are answered without the person.
  @base ~w(-p --input-format stream-json --output-format stream-json --verbose
           --include-partial-messages --forward-subagent-text --permission-prompt-tool stdio)
  # Refused even by an agent that never asks: macOS's pkill reads an option
  # after its pattern as one more pattern, so `pkill -f "mix test" -P 1`
  # ended everything with a 1 in its command line, Loopyard and the desktop
  # among it (2026-12-30). `AgentSettings.decide/4` refuses the same for the
  # others.
  @own_settings %{
    "permissions" => %{
      "ask" => ["SendMessage"],
      "deny" => for(o <- ~w(P u U g G t s F), do: "Bash(pkill * -#{o} *)")
    }
  }

  # Appended to Claude's own system prompt. The one thing it must know is that
  # nobody is looking at a terminal.
  @instruction """
  Read that file: an image you Read is shown to them \
  inline in the chat. Write deletions \
  Claude Code can check, or it stops to ask about them: rm only literal absolute paths (rm -rf /tmp/shots, not rm -rf $DIR \
  or rm -f $D/*.png, and never in the same command as a cd); where a variable \
  is needed, write "${DIR:?}".\
  """

  # Allowed without Claude Code's own prompt: do_action and confirm are the
  # person's approval already, shown by Loopyard.
  @tools ~w(mcp__loopyard__open_port mcp__loopyard__close_port mcp__loopyard__list_ports
            mcp__loopyard__list_actions mcp__loopyard__do_action mcp__loopyard__confirm
            mcp__loopyard__health mcp__loopyard__list_agents mcp__loopyard__send_message)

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
    config = mcp_config(tools)

    tool_args =
      if config,
        do: ["--mcp-config=" <> config, "--allowedTools=" <> Enum.join(@tools, ",")],
        else: []

    brief = Context.brief(config != nil, files, @instruction)

    %{
      cmd: Application.get_env(:loopyard, :claude_cmd, "claude"),
      args:
        @base ++
          settings() ++
          named(agent) ++
          resume(agent) ++
          model(agent) ++
          effort(agent) ++ tool_args ++ files_args(files) ++ ["--append-system-prompt", brief],
      cwd: Context.expand(agent.folder, home),
      env: %{
        "CLAUDE_CODE_OAUTH_TOKEN" => token,
        # How long the Loopyard tools may take to start. Claude Code's own 30 s
        # ran out on a machine at a load of 800, and the agent was left
        # without them (2026-12-23).
        "MCP_TIMEOUT" => "180000",
        "MCP_TOOL_TIMEOUT" => Integer.to_string(@tool_wait_ms),
        "CLAUDE_CODE_MCP_TOOL_IDLE_TIMEOUT" => Integer.to_string(@tool_wait_ms)
      }
    }
  end

  defp named(%Agent{} = agent), do: ["--name", session_name(agent)]

  # The settings every Claude Code agent starts with, on every machine
  # (`Loopyard.AgentSettings`), with Loopyard's own. Given at launch they
  # sit above the machine's own settings file (Claude Code's "flagSettings").
  defp settings,
    do: ["--settings", Jason.encode!(Loopyard.AgentSettings.claude_settings(@own_settings))]

  defdelegate session_name(agent), to: Loopyard.Claude.Messaging
  defdelegate addressed(to), to: Loopyard.Claude.Messaging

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

  @impl true
  def launch(agent, token, facts, tools, files, version) do
    spec = start_spec(agent, token, facts["home"], tools, files)
    claude_program(agent.machine_id, facts, version, spec)
  end

  # Claude Code as the machine has it: the `claude` its updater keeps
  # current, or the version agents are pinned at. A pinned version that is
  # missing is fetched first, and the start waits for that. With none
  # pinned, a machine without Claude Code has it installed by its runner as
  # the agent starts (`LoopyardRunner.Proc`).
  defp claude_program(machine_id, facts, version, spec) do
    program = with(%{program: p} <- Installs.tool("claude"), do: p, else: (_ -> "claude"))
    versions = get_in(facts, ["acp", "versions", program]) || %{}

    cond do
      version && is_binary(versions[version]) ->
        %{spec | cmd: versions[version]}

      version && Installs.spec(facts, "claude") != nil ->
        Installs.start(machine_id, "claude@" <> version)

        {:wait,
         "Fetching Claude Code #{version} on this machine first; the agent starts by itself when it is there."}

      true ->
        spec
    end
  end

  @impl true
  def current_version(facts) do
    # A runner that keeps Loopyard's own builds first (`per_machine?`) runs
    # the newest of them that has not failed there; one from before runs
    # what `claude` on the machine's PATH says it is. Either falls back to
    # the other.
    own = Installs.in_use(facts, "claude")
    path = path_version(facts)

    if Installs.per_machine?(facts), do: own || path, else: path || own
  end

  defp path_version(facts) do
    with v when is_binary(v) <- facts["claude"],
         [version] <- Regex.run(~r/\d+\.\d+\.\d+[\w.-]*/, v),
         do: version,
         else: (_ -> nil)
  end
end
