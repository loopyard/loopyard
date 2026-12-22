defmodule Loopyard.Codex do
  @moduledoc """
  How a Codex agent is started: OpenAI's Codex, spoken to over the Agent
  Client Protocol through `codex-acp`, with the runner's ACP bridge
  (`loopyard runner acp`, `LoopyardRunner.Acp`) in between so the rest of
  Loopyard reads it as it reads Claude Code.

  An account's credential is the `auth.json` Codex keeps for a sign-in: a
  ChatGPT sign-in's tokens, or an API key (`Loopyard.Accounts`). It rides
  in the process's environment (`LOOPYARD_CODEX_AUTH`), and the bridge puts
  it in a Codex home of the account's own on that machine, which Codex then
  keeps fresh.
  """

  @behaviour Loopyard.Inference.Launcher

  alias Loopyard.{Agent, Inference.Context}

  @agent "codex-acp"
  @image_instruction "call view_image on that file. Loopyard shows it inline in chat. Do not embed local file paths in Markdown."

  @doc "The program each machine runs for a Codex agent."
  def agent_program, do: @agent

  @doc """
  What a runner needs to start a Codex agent, like `Loopyard.Claude.start_spec/5`.
  `acp` is the machine's "acp" fact: how to start its bridge. `version` is
  the codex-acp to run (`Loopyard.AgentVersions`), nil for the newest; the
  bridge installs it there when it is missing. Nil when the machine cannot
  run one.
  """
  def start_spec(%Agent{} = agent, credential, home, acp, tools, files, version \\ nil)
      when is_binary(credential) do
    with %{"command" => command, "args" => args} <- acp do
      mcp = mcp_servers(tools)
      cwd = Context.expand(agent.folder, home)

      flags =
        ["--cwd", cwd, "--codex-account", agent.account_id] ++
          resume(agent) ++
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
          (acp["env"] || %{})
          |> config(Loopyard.AgentSettings.codex_config())
          |> Map.put("LOOPYARD_CODEX_AUTH", auth_json(credential))
      }
    else
      _ -> nil
    end
  end

  # The settings every Codex agent starts with (`Loopyard.AgentSettings`),
  # as the JSON codex-acp merges into the session's config (its
  # `CODEX_CONFIG`; the runner's bridge adds Loopyard's tools to it). Over
  # anything the machine's bridge was started with.
  defp config(env, pass) when map_size(pass) == 0, do: env

  defp config(env, pass) do
    was =
      with json when is_binary(json) <- env["CODEX_CONFIG"],
           {:ok, %{} = map} <- Jason.decode(json),
           do: map,
           else: (_ -> %{})

    Map.put(env, "CODEX_CONFIG", Jason.encode!(Map.merge(was, pass)))
  end

  @doc """
  A credential as Codex's `auth.json`: kept as given when it is one already
  (a ChatGPT sign-in), or made from an API key.
  """
  def auth_json("{" <> _ = json), do: json

  def auth_json(key),
    do: Jason.encode!(%{"auth_mode" => "apikey", "OPENAI_API_KEY" => String.trim(key)})

  defp resume(%Agent{session_id: id} = agent) when is_binary(id) and id != "",
    do: ["--resume", id] ++ opt("--fork-at", agent.resume_at)

  defp resume(_), do: []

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

  @impl true
  def launch(agent, token, facts, tools, files, version) do
    start_spec(agent, token, facts["home"], facts["acp"], tools, files, version) ||
      {:error, "This machine's Loopyard is too old to run Codex. Run its install line again."}
  end

  @impl true
  # The newest codex-acp the machine keeps that has not failed there.
  def current_version(facts), do: Loopyard.Installs.in_use(facts, "codex")
end
