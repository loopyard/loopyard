defmodule Mix.Tasks.Runner do
  @shortdoc "Run a runner from this checkout"
  @moduledoc """
  `loopyard runner start`, from a checkout instead of the packed program:

      mix runner --url http://127.0.0.1:4040 --name studio

  The flags are the ones `loopyard runner start` takes (`LoopyardRunner.CLI`).

  `mix runner mcp --home DIR --agent PROC` is `loopyard runner mcp`: the
  Loopyard tools for one process, on stdio (`LoopyardRunner.MCP`). A runner
  started from a checkout names that as its tools' program.
  """
  use Mix.Task

  @impl true
  def run(["mcp" | args]) do
    # stdout is the MCP stream: nothing else may be written to it.
    Mix.shell(Mix.Shell.Quiet)
    :logger.remove_handler(:default)
    LoopyardRunner.MCP.main(args)
  end

  def run(["install-agent" | args]) do
    Mix.shell(Mix.Shell.Quiet)
    :logger.remove_handler(:default)
    System.halt(LoopyardRunner.Tools.main(args))
  end

  def run(["acp" | args]) do
    # stdout is the agent's stream to Loopyard: nothing else may be written to it.
    Mix.shell(Mix.Shell.Quiet)
    :logger.remove_handler(:default)
    System.halt(LoopyardRunner.Acp.main(args))
  end

  def run(args) do
    Mix.Task.run("app.start")
    Application.put_env(:loopyard_runner, :program, program())

    case LoopyardRunner.CLI.start(args) do
      :ok -> Process.sleep(:infinity)
      {:error, text} -> Mix.raise(text <> "\n\n" <> LoopyardRunner.CLI.usage())
    end
  end

  # This same task, run from this folder with the same build, as a program
  # Claude Code can start with no folder of its own.
  defp program do
    env =
      for key <- ["MIX_ENV", "MIX_BUILD_PATH"],
          value = System.get_env(key),
          into: %{},
          do: {key, value}

    # Claude Code ends an MCP server with SIGINT: let that stop it, as it
    # does the packed file, rather than open Erlang's break menu on stdout.
    env = Map.put(env, "ELIXIR_ERL_OPTIONS", "+Bd")

    {"/bin/sh", ["-c", ~s(cd "$0" && exec mix runner "$@"), File.cwd!()], env}
  end
end
