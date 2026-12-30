defmodule Loopyard.Gemini do
  @moduledoc """
  How a Gemini agent is started: Google's own Antigravity CLI, unmodified,
  spoken to over the Agent Client Protocol (`agy acp`) through the runner's
  bridge (`LoopyardRunner.Acp`, `LoopyardRunner.Acp.Antigravity`).

  An account's credential is a Google sign-in or a Gemini API key. It is kept
  here and goes with each start in that process's environment
  (`LOOPYARD_GEMINI_AUTH`, which the bridge puts where the CLI reads it, or
  `GEMINI_API_KEY`), so every node can run the account and none has to be
  signed in.
  """
  @behaviour Loopyard.Inference.Launcher

  alias Loopyard.{Agent, Gemini.Credentials, Inference.Context}

  @agent "agy"
  @image_instruction "put it in the folder attach_file names, then call attach_file with its filename. Loopyard shows it in chat. Do not embed local file paths in Markdown."

  @impl true
  def launch(%Agent{} = agent, credential, facts, tools, files, version) do
    case facts["acp"] do
      %{"command" => command, "args" => args} = acp ->
        mcp = mcp_servers(tools)
        cwd = Context.expand(agent.folder, facts["home"])
        google? = Credentials.google?(credential)

        flags =
          ["--cwd", cwd, "--antigravity-account", agent.account_id] ++
            if(google?, do: ["--antigravity-google"], else: []) ++
            opt("--resume", agent.session_id) ++
            opt("--agent-version", version) ++
            opt("--model", agent.model) ++
            opt("--effort", agent.effort) ++
            if(mcp == [], do: [], else: ["--mcp", Jason.encode!(mcp)]) ++
            ["--brief", Context.brief(mcp != [], files, @image_instruction)]

        %{
          cmd: command,
          args: args ++ flags ++ ["--", @agent],
          cwd: cwd,
          env:
            Map.put(
              acp["env"] || %{},
              if(google?, do: "LOOPYARD_GEMINI_AUTH", else: "GEMINI_API_KEY"),
              credential
            )
        }

      _ ->
        {:error, "This machine's Loopyard is too old to run Gemini. Run its install line again."}
    end
  end

  @impl true
  def current_version(facts), do: Loopyard.Installs.in_use(facts, "gemini")

  defp opt(_flag, value) when value in [nil, ""], do: []
  defp opt(flag, value), do: [flag, value]

  # The Loopyard tools, as ACP names an MCP server.
  defp mcp_servers({%{"command" => command, "args" => args} = mcp, proc})
       when is_binary(command) and is_list(args) and is_binary(proc) do
    env = for {k, v} <- mcp["env"] || %{}, do: %{"name" => k, "value" => v}

    [
      %{
        "name" => "loopyard",
        "command" => command,
        "args" => args ++ ["--agent", proc],
        "env" => env
      }
    ]
  end

  defp mcp_servers(_), do: []
end
