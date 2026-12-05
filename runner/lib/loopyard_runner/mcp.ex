defmodule LoopyardRunner.MCP do
  @moduledoc """
  The Loopyard tools a Claude Code process gets: a small MCP server on stdio.

      loopyard runner mcp --home ~/.loopyard2/runner --agent <proc>

  Claude Code starts it (the mothership names it in `--mcp-config`) and
  speaks JSON-RPC to it, one message per line: `initialize`, `tools/list`,
  `tools/call`. Each call is passed to the runner working out of `--home`
  over its socket file (`LoopyardRunner.Ports`), which checks that this
  program is part of the process it names. Nothing here keeps state.

  The tools are `open_port`, `close_port` and `list_ports`.
  """

  @version Mix.Project.config()[:version]

  @intro "You are running under Loopyard, which the person uses to talk to you " <>
           "and watch your work, often from a phone on another machine. "

  @tools [
    %{
      "name" => "open_port",
      "description" =>
        @intro <>
          "Call this right after you start a dev server or anything else that listens on a port, " <>
          "so the person can open it from Loopyard: Loopyard gives it an address of its own and " <>
          "carries the traffic to this machine. Returns that address; tell the person. Register " <>
          "every server you start, and call close_port when you stop one.",
      "inputSchema" => %{
        "type" => "object",
        "properties" => %{
          "port" => %{
            "type" => "integer",
            "minimum" => 1,
            "maximum" => 65_535,
            "description" => "The port the server listens on, on this machine."
          },
          "name" => %{
            "type" => "string",
            "description" => "A few words for what it is, such as \"Rails app\" or \"Storybook\"."
          }
        },
        "required" => ["port"]
      }
    },
    %{
      "name" => "close_port",
      "description" =>
        @intro <> "Call this when a server you registered with open_port has stopped.",
      "inputSchema" => %{
        "type" => "object",
        "properties" => %{
          "port" => %{"type" => "integer", "minimum" => 1, "maximum" => 65_535}
        },
        "required" => ["port"]
      }
    },
    %{
      "name" => "list_ports",
      "description" =>
        @intro <>
          "Lists the ports you have registered with open_port and their Loopyard addresses.",
      "inputSchema" => %{"type" => "object", "properties" => %{}}
    }
  ]

  @doc "The tools, as `tools/list` gives them."
  def tools, do: @tools

  @doc "Run on stdio until it closes. `args`: `--home DIR --agent PROC`."
  def main(args) do
    case OptionParser.parse(args, strict: [home: :string, agent: :string]) do
      {[home: home, agent: agent], [], []} ->
        socket = LoopyardRunner.Ports.socket(Path.expand(home))
        loop(&ask(socket, &1), agent)

      {[agent: agent, home: home], [], []} ->
        main(["--home", home, "--agent", agent])

      _ ->
        IO.puts(:stderr, "Usage: loopyard runner mcp --home DIR --agent PROC")
        {:error, :usage}
    end
  end

  defp loop(ask, agent) do
    case IO.binread(:stdio, :line) do
      line when is_binary(line) ->
        with {:ok, message} <- decode(line),
             reply when reply != nil <- handle(message, &ask.({&1, agent})) do
          IO.binwrite(:stdio, JSON.encode!(reply) <> "\n")
        end

        loop(ask, agent)

      _eof ->
        :ok
    end
  end

  defp decode(line) do
    case String.trim(line) do
      "" -> :skip
      text -> JSON.decode(text)
    end
  end

  @doc """
  The answer to one JSON-RPC message, or nil for a notification. `ask` is
  given `{:open, port, name}`, `{:close, port}` or `{:list}` and answers
  `{:ok, text}` or `{:error, text}`.
  """
  def handle(%{"id" => id, "method" => method} = message, ask) do
    case answer(method, message["params"] || %{}, ask) do
      {:error, code, text} ->
        %{"jsonrpc" => "2.0", "id" => id, "error" => %{"code" => code, "message" => text}}

      result ->
        %{"jsonrpc" => "2.0", "id" => id, "result" => result}
    end
  end

  def handle(_notification, _ask), do: nil

  defp answer("initialize", params, _ask) do
    %{
      "protocolVersion" => params["protocolVersion"] || "2025-06-18",
      "capabilities" => %{"tools" => %{}},
      "serverInfo" => %{"name" => "loopyard", "version" => @version},
      "instructions" =>
        "You are running under Loopyard. When you start a dev server or anything else that " <>
          "listens on a port, register it with open_port so the person can open it from Loopyard."
    }
  end

  defp answer("ping", _params, _ask), do: %{}
  defp answer("tools/list", _params, _ask), do: %{"tools" => @tools}

  defp answer("tools/call", %{"name" => name} = params, ask) do
    args = params["arguments"] || %{}

    reply =
      case {name, args["port"]} do
        {"list_ports", _} -> ask.({:list})
        {_, port} when not is_integer(port) or port < 1 or port > 65_535 -> port_error()
        {"open_port", port} -> ask.({:open, port, name(args["name"])})
        {"close_port", port} -> ask.({:close, port})
        _ -> {:error, "There is no tool called #{name}."}
      end

    {error?, text} =
      case reply do
        {:ok, text} -> {false, text}
        {:error, text} -> {true, text}
      end

    %{"content" => [%{"type" => "text", "text" => text}], "isError" => error?}
  end

  defp answer(method, _params, _ask), do: {:error, -32_601, "Method not found: #{method}"}

  defp port_error, do: {:error, "port must be a whole number from 1 to 65535."}

  defp name(name) when is_binary(name), do: name
  defp name(_), do: nil

  # One request to the runner, on a connection of its own.
  defp ask(socket, {request, agent}) do
    term =
      case request do
        {:open, port, name} -> {:open, agent, port, name}
        {:close, port} -> {:close, agent, port}
        {:list} -> {:list, agent}
      end

    with {:ok, conn} <-
           :gen_tcp.connect({:local, socket}, 0, [:binary, active: false, packet: 4], 5_000),
         :ok <- :gen_tcp.send(conn, :erlang.term_to_binary(term)),
         {:ok, bin} <- :gen_tcp.recv(conn, 0, 30_000) do
      :gen_tcp.close(conn)

      case :erlang.binary_to_term(bin, [:safe]) do
        {kind, text} when kind in [:ok, :error] and is_binary(text) -> {kind, text}
        _ -> {:error, "The runner gave an answer this does not understand."}
      end
    else
      _ ->
        {:error,
         "Loopyard's runner on this machine is not answering, so the port was not registered."}
    end
  end
end
