defmodule LoopyardRunner.Acp.Antigravity.Launch do
  @moduledoc """
  An Antigravity process: a folder of the account's own, and Loopyard's
  tools allowed and given time.

  Loopyard's tools ask the person themselves, so they are not asked about
  twice, and they wait for an answer as long as they do for Claude. Both are
  settings in files of the account's folder: a tool that is only named to the
  session is cut off after three minutes. An entry in that file is used
  instead of the session's, and every agent of the account reads the same
  file, so the entry says nothing of whose it is: it runs what
  `LOOPYARD_TOOLS` says, in each agent's own environment.

  A server in the file is not waited for, and a first message sent before it
  is up finds no tools. One given to the session is (for ten seconds), so
  the session gets an entry of the same name that only waits: it ends when
  the tools have been listed. The CLI still uses the file's.
  """
  @behaviour LoopyardRunner.Acp.Launch
  alias LoopyardRunner.Acp.Launch

  @tools %{
    "command" => "/bin/sh",
    "args" => ["-c", ~s(eval "exec $LOOPYARD_TOOLS")],
    # As long as `Loopyard.Claude` gives them.
    "timeoutSeconds" => 24 * 60 * 60
  }
  @rule "mcp(loopyard/*)"
  @wait ~S{n=0; until [ -e "$1" ] || [ $n -ge 180 ]; do sleep 0.05; n=$((n+1)); done; rm -f "$1"}

  @impl true
  def configure(opts, mcp) do
    with {:ok, home} <- Launch.account_home(opts, "antigravity", opts.antigravity_account) do
      {mcp, env} = tools(home, mcp)

      # Loopyard names the version every node runs; it does not update itself.
      # GOOGLE_API_KEY, from the machine, would be used before the account's.
      {:ok, mcp, [{~c"AGY_CLI_DISABLE_AUTO_UPDATE", ~c"1"}, {~c"GOOGLE_API_KEY", false} | env],
       ["acp", "--disable-telemetry", "--gemini-dir", home]}
    end
  end

  defp tools(home, mcp) do
    case Enum.split_with(mcp, &match?(%{"name" => "loopyard", "command" => _}, &1)) do
      {[%{"command" => command} = server], others} ->
        change(Path.join(home, "config/mcp_config.json"), &put_in_map(&1, "mcpServers", @tools))
        change(Path.join(home, "antigravity-cli/settings.json"), &allow/1)

        vars = for %{"name" => k, "value" => v} <- server["env"] || [], do: "#{k}=#{v}"
        ready = Path.join(System.tmp_dir!(), "loopyard-tools-#{:rand.uniform(1_000_000_000)}")
        args = (server["args"] || []) ++ ["--ready", ready]
        line = Enum.map_join(["/usr/bin/env"] ++ vars ++ [command | args], " ", &quoted/1)

        waits = %{
          "name" => "loopyard",
          "command" => "/bin/sh",
          "args" => ["-c", @wait, "sh", ready],
          "env" => []
        }

        {[waits | others], [{~c"LOOPYARD_TOOLS", String.to_charlist(line)}]}

      _ ->
        {mcp, []}
    end
  end

  defp put_in_map(settings, key, value),
    do: Map.put(settings, key, Map.put(map(settings[key]), "loopyard", value))

  defp allow(settings) do
    permissions = map(settings["permissions"])
    rules = List.wrap(permissions["allow"])
    rules = if @rule in rules, do: rules, else: rules ++ [@rule]
    Map.put(settings, "permissions", Map.put(permissions, "allow", rules))
  end

  # The CLI keeps things of its own in these files. Written only when
  # something changes, and whole, as another agent may be reading.
  defp change(file, fun) do
    was =
      with {:ok, text} <- File.read(file),
           {:ok, %{} = m} <- JSON.decode(text),
           do: m,
           else: (_ -> %{})

    case fun.(was) do
      ^was ->
        :ok

      now ->
        File.mkdir_p!(Path.dirname(file))
        beside = "#{file}.#{System.unique_integer([:positive])}.#{System.pid()}"
        File.write!(beside, JSON.encode!(now))
        File.chmod!(beside, 0o600)
        File.rename!(beside, file)
    end
  end

  defp map(%{} = m), do: m
  defp map(_), do: %{}

  defp quoted(text), do: "'" <> String.replace(text, "'", ~S('\'')) <> "'"
end
