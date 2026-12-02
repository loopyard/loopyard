import Config

# A runner is told three things: where its mothership is, the join token that
# mothership issued for this machine, and what to call the machine. The token
# can come from a file so it never sits in a process listing or a shell
# history.
if url = System.get_env("LOOPYARD_URL") do
  token =
    case {System.get_env("LOOPYARD_RUNNER_TOKEN"), System.get_env("LOOPYARD_RUNNER_TOKEN_FILE")} do
      {token, _} when is_binary(token) and token != "" -> token
      {_, file} when is_binary(file) and file != "" -> file |> File.read!() |> String.trim()
      _ -> raise "set LOOPYARD_RUNNER_TOKEN or LOOPYARD_RUNNER_TOKEN_FILE"
    end

  {:ok, host} = :inet.gethostname()

  config :loopyard_runner,
    url: url,
    token: token,
    machine: System.get_env("LOOPYARD_MACHINE") || to_string(host)
end

if dir = System.get_env("LOOPYARD_RUNNER_HOME") do
  config :loopyard_runner, state_dir: dir
end
