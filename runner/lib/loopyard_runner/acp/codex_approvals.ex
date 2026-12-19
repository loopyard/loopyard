defmodule LoopyardRunner.Acp.CodexApprovals do
  @moduledoc """
  ACP's stdio descriptor cannot carry Codex's tool timeout. Configure just
  Loopyard through codex-acp's per-process config, leaving other tools in ACP.
  Reserve a minute for delivery of the decision before the client gives up.
  """
  @seconds 1800
  @window (@seconds - 60) * 1000

  def configure(servers, env, inherited) do
    with [%{"command" => command, "args" => args, "env" => vars} = server] <-
           Enum.filter(servers, &match?(%{"name" => "loopyard"}, &1)),
         {:ok, config} when is_map(config) <- JSON.decode(inherited || "{}"),
         existing when is_map(existing) <- Map.get(config, "mcp_servers", %{}) do
      vars = Map.new(vars, fn %{"name" => k, "value" => v} -> {k, v} end)

      local = %{
        "command" => command,
        "args" => args,
        "env" => Map.put(vars, "LOOPYARD_TIMED_APPROVALS", "1"),
        "tool_timeout_sec" => @seconds
      }

      config = Map.put(config, "mcp_servers", Map.put(existing, "loopyard", local))

      {List.delete(servers, server),
       [{~c"CODEX_CONFIG", String.to_charlist(JSON.encode!(config))} | env]}
    else
      _ -> {servers, env}
    end
  end

  # Older clients wait five minutes and don't timestamp their requests.
  def deadline(%{"approval_started_at" => start}, now) when is_integer(start),
    do: min(start, now) + @window

  def deadline(_, now), do: now + 270_000
end
