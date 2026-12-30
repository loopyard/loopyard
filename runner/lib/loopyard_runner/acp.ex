defmodule LoopyardRunner.Acp do
  @moduledoc """
  Runs an agent that speaks the Agent Client Protocol under Loopyard:

      loopyard runner acp [--resume ID] [--model M] [--effort E] [--mode M]
                          [--brief TEXT] [--mcp JSON] -- codex-acp

  The runner starts this where it would start Claude Code. It starts the
  agent named after `--`, and from then on stdin and stdout are Loopyard's
  stream-json and the agent's are ACP; `LoopyardRunner.Acp.Translate` turns
  each into the other, and `LoopyardRunner.Acp.Harness` says what each kind
  of agent does in its own way. What the agent writes to stderr goes to this
  program's stderr, which the runner keeps. When the agent ends, this ends
  with its status.
  """

  alias LoopyardRunner.Acp.{Harness, Translate}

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
    antigravity_google: :boolean,
    agent_version: :string
  ]

  @doc "Run until the agent ends. Answers the exit status."
  def main(args) do
    with {flags, [cmd | cmd_args]} <- split(args),
         {opts, [], []} <- OptionParser.parse(flags, strict: @flags),
         _ = opts[:home] && Application.put_env(:loopyard_runner, :state_dir, opts[:home]),
         {:ok, exe} <- find(cmd, opts[:agent_version]),
         {:ok, mcp} <- mcp(opts[:mcp]),
         opts = Map.new(opts),
         {:ok, mcp, env, given} <- Harness.for(opts).launch.configure(opts, mcp) do
      env = env ++ for({k, v} <- LoopyardRunner.Tools.run_env(cmd), do: {~c"#{k}", ~c"#{v}"})

      # The folder is said: started through `mix runner`, this program runs
      # in the checkout, not where the agent works.
      cwd = opts[:cwd] || File.cwd!()
      run(exe, given ++ cmd_args, env, Map.merge(opts, %{mcp: mcp, cwd: cwd}))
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

      {:quiet, ref} ->
        loop(port, step(port, t, &Translate.quiet(&1, ref)), partial)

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

      {:quiet, ms, ref} ->
        Process.send_after(self(), {:quiet, ref}, ms)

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
