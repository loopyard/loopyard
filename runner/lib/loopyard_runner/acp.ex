defmodule LoopyardRunner.Acp do
  @moduledoc """
  Runs an agent that speaks the Agent Client Protocol under Loopyard:

      loopyard runner acp [--resume ID] [--model M] [--effort E] [--mode M]
                          [--brief TEXT] [--mcp JSON] -- codex-acp

  The runner starts this where it would start Claude Code. It starts the
  agent named after `--`, and from then on stdin and stdout are Loopyard's
  stream-json and the agent's are ACP; `LoopyardRunner.Acp.Translate` turns
  each into the other. What the agent writes to stderr goes to this
  program's stderr, which the runner keeps. When the agent ends, this ends
  with its status.
  """

  alias LoopyardRunner.Acp.Translate

  @flags [
    resume: :string,
    fork_at: :string,
    model: :string,
    effort: :string,
    mode: :string,
    brief: :string,
    mcp: :string,
    home: :string,
    cwd: :string,
    codex_account: :string,
    antigravity_account: :string,
    agent_version: :string
  ]

  @doc "Run until the agent ends. Answers the exit status."
  def main(args) do
    with {flags, [cmd | cmd_args]} <- split(args),
         {opts, [], []} <- OptionParser.parse(flags, strict: @flags),
         _ = opts[:home] && Application.put_env(:loopyard_runner, :state_dir, opts[:home]),
         {:ok, exe} <- find(cmd, opts[:agent_version]),
         {:ok, mcp} <- mcp(opts[:mcp]),
         {:ok, env} <- codex_home(opts),
         {:ok, env, cmd_args} <- antigravity(opts, env, cmd_args) do
      env = env ++ for({k, v} <- LoopyardRunner.Tools.run_env(cmd), do: {~c"#{k}", ~c"#{v}"})

      # The folder is said: started through `mix runner`, this program runs
      # in the checkout, not where the agent works.
      {mcp, env} =
        if opts[:codex_account] do
          LoopyardRunner.Acp.CodexApprovals.configure(mcp, env, System.get_env("CODEX_CONFIG"))
        else
          {mcp, env}
        end

      cwd = opts[:cwd] || File.cwd!()
      opts = opts |> Map.new() |> Map.put(:mcp, mcp) |> Map.put(:cwd, cwd)
      run(exe, cmd_args, env, opts)
    else
      # The agent could not be had here (not there, and not fetched): not
      # something the version did (`LoopyardRunner.Tools.unavailable/0`).
      {:unavailable, text} ->
        IO.puts(:stderr, text)
        LoopyardRunner.Tools.unavailable()

      {:error, text} ->
        IO.puts(:stderr, text)
        1

      _ ->
        IO.puts(:stderr, "Usage: loopyard runner acp [flags] -- AGENT [ARGS]")
        1
    end
  end

  defp split(args) do
    case Enum.split_while(args, &(&1 != "--")) do
      {flags, ["--" | cmd]} when cmd != [] -> {flags, cmd}
      _ -> :usage
    end
  end

  # A path, or an agent Loopyard installs (`LoopyardRunner.Tools`): the
  # version asked for, else the newest here that has not failed, installed
  # first when there is none. (The runner that started this rolls the
  # tool forward, `LoopyardRunner.Proc`.)
  #
  # Which version it runs is said on stderr first ("Running codex-acp
  # 2.16.1."), so the mothership knows what it tried even when the agent
  # ends before saying so itself.
  defp find(cmd, version) do
    say = &IO.puts(:stderr, &1)

    found =
      cond do
        String.contains?(cmd, "/") ->
          if File.regular?(cmd), do: {:ok, cmd}, else: {:error, "#{cmd} is not there"}

        version ->
          LoopyardRunner.Tools.ensure(cmd, version, say)

        exe = LoopyardRunner.Tools.find(cmd) ->
          {:ok, exe}

        true ->
          LoopyardRunner.Tools.ensure(cmd, nil, say)
      end

    case found do
      {:ok, exe} ->
        with {v, _} <- Enum.find(LoopyardRunner.Tools.versions(cmd), &(elem(&1, 1) == exe)),
             do: say.("Running #{cmd} #{v}.")

        {:ok, exe}

      {:error, text} ->
        if String.contains?(cmd, "/"), do: {:error, text}, else: {:unavailable, text}
    end
  end

  defp mcp(nil), do: {:ok, []}

  defp mcp(json) do
    case JSON.decode(json) do
      {:ok, list} when is_list(list) -> {:ok, list}
      _ -> {:error, "--mcp takes a JSON list of ACP mcpServers"}
    end
  end

  @doc """
  The Codex home of an account on this machine (`--codex-account`), under
  the runner's folder: made private, and given the account's sign-in from
  `LOOPYARD_CODEX_AUTH` unless the one already there is the same sign-in
  and as fresh (Codex refreshes it in place). Answers the environment for
  the agent: `CODEX_HOME` set, the sign-in itself taken out.
  """
  def codex_home(opts) do
    auth = System.get_env("LOOPYARD_CODEX_AUTH")
    unset = [{~c"LOOPYARD_CODEX_AUTH", false}]

    case opts[:codex_account] do
      nil ->
        {:ok, unset}

      account ->
        if account =~ ~r/\A[A-Za-z0-9_-]+\z/ do
          home = Path.join([opts[:home] || LoopyardRunner.state_dir(), "codex", account])
          File.mkdir_p!(home)
          File.chmod!(home, 0o700)
          if auth, do: keep_auth(Path.join(home, "auth.json"), auth)
          {:ok, [{~c"CODEX_HOME", String.to_charlist(home)} | unset]}
        else
          {:error, "--codex-account takes an account id"}
        end
    end
  end

  defp antigravity(opts, env, args) do
    case opts[:antigravity_account] do
      nil ->
        {:ok, env, args}

      account ->
        home = opts[:home] || LoopyardRunner.state_dir()

        with {:ok, more, given} <- LoopyardRunner.Acp.Antigravity.configure(account, home),
             do: {:ok, env ++ more, given ++ args}
    end
  end

  defp keep_auth(file, given) do
    here =
      with {:ok, text} <- File.read(file), {:ok, m} <- JSON.decode(text), do: m, else: (_ -> nil)

    new = with {:ok, m} <- JSON.decode(given), do: m, else: (_ -> nil)

    unless fresher?(here, new) do
      File.write!(file, given)
      File.chmod!(file, 0o600)
    end
  end

  # The file here is the same ChatGPT sign-in, refreshed since the one given.
  defp fresher?(%{"tokens" => %{"account_id" => a}, "last_refresh" => here}, %{
         "tokens" => %{"account_id" => a},
         "last_refresh" => given
       })
       when is_binary(here) and is_binary(given),
       do: here >= given

  defp fresher?(_, _), do: false

  defp run(exe, args, env, opts) do
    port =
      Port.open({:spawn_executable, String.to_charlist(exe)}, [
        :binary,
        :exit_status,
        {:line, 1_048_576},
        {:args, args},
        {:env, env},
        {:cd, String.to_charlist(opts.cwd)}
      ])

    me = self()

    spawn_link(fn -> read_stdin(me) end)

    {t, out} = Translate.start(opts)
    loop(port, emit(port, out, t), [])
  end

  defp read_stdin(to) do
    # The release's standard IO device uses Unicode. Binary IO would treat
    # UTF-8 bytes as Latin-1, corrupting replies and dropping non-Latin input.
    case IO.read(:stdio, :line) do
      line when is_binary(line) ->
        send(to, {:stdin, line})
        read_stdin(to)

      _eof ->
        send(to, :stdin_closed)
    end
  end

  # `partial` is a line from the agent longer than one chunk, so far.
  defp loop(port, t, partial) do
    receive do
      {:stdin, line} ->
        t =
          with {:ok, m} <- decode(line),
               do: step(port, t, &Translate.from_loopyard(&1, m)),
               else: (_ -> t)

        loop(port, t, partial)

      {^port, {:data, {:noeol, chunk}}} ->
        loop(port, t, [partial, chunk])

      {^port, {:data, {:eol, chunk}}} ->
        line = IO.iodata_to_binary([partial, chunk])

        t =
          with {:ok, m} <- decode(line),
               do: step(port, t, &Translate.from_agent(&1, m)),
               else: (_ -> t)

        loop(port, t, [])

      {:steering_timeout, id} ->
        loop(port, step(port, t, &Translate.steering_timeout(&1, id)), partial)

      {^port, {:exit_status, status}} ->
        status

      :stdin_closed ->
        # Loopyard is gone: so is the agent.
        Port.close(port)
        0
    end
  end

  defp step(port, t, fun) do
    {t, out} = fun.(t)
    emit(port, out, t)
  end

  defp emit(port, out, t) do
    Enum.each(out, fn
      {:loopyard, m} ->
        IO.write(:stdio, JSON.encode!(m) <> "\n")

      {:view_image, id, path, parent} ->
        content = LoopyardRunner.Acp.Image.content(path, t.opts.cwd)
        result = Translate.image_result(id, content)
        IO.write(:stdio, JSON.encode!(Map.put(result, "parent_tool_use_id", parent)) <> "\n")

      {:agent, m} ->
        if m["method"] == "_session/steering",
          do: Process.send_after(self(), {:steering_timeout, m["id"]}, 30_000)

        Port.command(port, JSON.encode!(m) <> "\n")

      {:exit, status, why} ->
        IO.puts(:stderr, why)
        System.halt(status)
    end)

    t
  end

  defp decode(line) do
    case String.trim(line) do
      "" -> :skip
      text -> JSON.decode(text)
    end
  end
end
