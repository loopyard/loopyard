# Stand in only for codex-acp. Follow its native configuration all the way
# to Loopyard's actual stdio helper and check it while a proposal is pending.
send_json = fn message -> IO.puts(JSON.encode!(Map.put(message, :jsonrpc, "2.0"))) end

respond = fn result ->
  %{"id" => id} = JSON.decode!(IO.read(:line))
  send_json.(%{id: id, result: result})
end

respond.(%{protocolVersion: 1})
respond.(%{sessionId: "tools"})
%{"id" => prompt, "method" => "session/prompt"} = JSON.decode!(IO.read(:line))

config = JSON.decode!(System.fetch_env!("CODEX_CONFIG"))["mcp_servers"]["loopyard"]
%{"command" => exe, "args" => args, "env" => env} = config

port =
  Port.open({:spawn_executable, exe}, [
    :binary,
    {:line, 65536},
    args: args,
    env: Enum.map(env, fn {k, v} -> {String.to_charlist(k), String.to_charlist(v)} end)
  ])

call = fn id, name, args ->
  message = %{
    jsonrpc: "2.0",
    method: "tools/call",
    id: id,
    params: %{name: name, arguments: args}
  }

  Port.command(port, [JSON.encode!(message), "\n"])
end

call.(1, "confirm", %{what: "Synthetic receipt ✓", routine: false})
call.(2, "list_actions", %{})

for _ <- 1..2 do
  receive do
    {^port, {:data, {:eol, line}}} ->
      text =
        case JSON.decode!(line) do
          %{"id" => 2, "result" => %{"isError" => false}} ->
            "Actions available."

          %{
            "id" => 1,
            "result" => %{"content" => [%{"text" => "Declined: Synthetic receipt ✓" <> _}]}
          } ->
            "Receipt declined."

          _ ->
            "Tool failed."
        end

      send_json.(%{
        method: "session/update",
        params: %{
          sessionId: "tools",
          update: %{
            sessionUpdate: "agent_message_chunk",
            content: %{type: "text", text: text}
          }
        }
      })
  end
end

send_json.(%{id: prompt, result: %{stopReason: "end_turn"}})
IO.read(:eof)
