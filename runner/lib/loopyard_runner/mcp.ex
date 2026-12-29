defmodule LoopyardRunner.MCP do
  @moduledoc """
  The Loopyard tools a harness process gets: a small MCP server on stdio.

      loopyard runner mcp --home ~/.loopyard2/runner --agent <proc>

  The harness starts it (the mothership names it in `--mcp-config`) and
  speaks JSON-RPC to it, one message per line: `initialize`, `tools/list`,
  `tools/call`. Each call is passed to the runner working out of `--home`
  over its socket file (`LoopyardRunner.Ports`), which checks that this
  program is part of the process it names. Nothing here keeps state.

  The tools are `open_port`, `close_port` and `list_ports`; `health`, the
  fleet's figures from the mothership and this folder's size from here;
  `list_agents`, the person's other agents from the mothership; and
  `list_actions`, `do_action` and `confirm`, which ask the person through
  Loopyard and wait for the answer (`Loopyard.Actions` on the mothership).
  `do_action` and `confirm` are answered in a process of their own, so one
  waiting for the person holds up no other call.
  """

  alias LoopyardRunner.MCP.Connection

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
      "name" => "list_actions",
      "description" =>
        @intro <>
          "Lists what you can change about this agent in Loopyard (its name, group, model, " <>
          "effort, account) and how to request a restart. Use " <>
          "do_action.",
      "inputSchema" => %{"type" => "object", "properties" => %{}}
    },
    %{
      "name" => "do_action",
      "description" =>
        @intro <>
          "Change something about this agent in Loopyard (see list_actions), such as renaming it " <>
          "when the person asks. To restart this agent, use action restart, value now, and give a reason in why. " <>
          "Restart always requires the person's approval and ends this process. For other changes, " <>
          "this waits for their answer, which it returns. Never change Loopyard's files or " <>
          "server any other way.",
      "inputSchema" => %{
        "type" => "object",
        "properties" => %{
          "action" => %{
            "type" => "string",
            "description" => "The action, as list_actions names it (\"rename\", \"model\", ...)."
          },
          "value" => %{"type" => "string", "description" => "What it becomes."},
          "why" => %{
            "type" => "string",
            "description" => "A few words on why, shown to the person with it."
          }
        },
        "required" => ["action", "value"]
      }
    },
    %{
      "name" => "confirm",
      "description" =>
        @intro <>
          "Ask the person to approve something you are about to do outside Loopyard before " <>
          "you do it: deploying, pushing, publishing, deleting, restarting a server, anything " <>
          "that reaches other people or cannot be undone. They see it and approve or decline; " <>
          "this waits for their answer. Do it only if the answer is that it was approved. Set " <>
          "routine only for something small and reversible: the person may have those approved " <>
          "for them.",
      "inputSchema" => %{
        "type" => "object",
        "properties" => %{
          "what" => %{
            "type" => "string",
            "description" => "What you will do, in a short line: \"Push main to GitHub\"."
          },
          "why" => %{"type" => "string", "description" => "A few words on why, if not plain."},
          "routine" => %{"type" => "boolean", "description" => "Small and reversible."}
        },
        "required" => ["what"]
      }
    },
    %{
      "name" => "health",
      "description" =>
        @intro <>
          "How the machines and accounts you share are doing, in a few lines: the week's " <>
          "inference used, each machine's CPU, memory and disk, which other agents are " <>
          "working, and how much this folder takes on disk. Ask before something heavy " <>
          "(a large build or download, a long test run, starting sub-agents) or when " <>
          "something is slow or failing for lack of room.",
      "inputSchema" => %{"type" => "object", "properties" => %{}}
    },
    %{
      "name" => "list_agents",
      "description" =>
        "The person's other agents in Loopyard, one line each: name, group, folder, " <>
          "machine and what it is doing. Use it when a message seems meant for another " <>
          "agent, then ask the person which they meant. IDs identify recipients for send_message.",
      "inputSchema" => %{"type" => "object", "properties" => %{}}
    },
    %{
      "name" => "send_message",
      "description" =>
        @intro <>
          "Propose sending plain text to another Loopyard agent. Get its exact ID from list_agents. " <>
          "To pass on a file (a screenshot, an image, a PDF, a log), put its path in attachments " <>
          "instead of writing the path in the message: the recipient may be on another machine, " <>
          "and gets the file itself, as it would from the person. When you forward a person's " <>
          "message that had attachments, attach those files too. The person reviews the full " <>
          "message and its attachments before delivery. Never retry uncertain delivery. " <>
          "Delivery does not wait for a reply.",
      "inputSchema" => %{
        "type" => "object",
        "properties" => %{
          "recipient" => %{"type" => "string", "description" => "The recipient agent ID."},
          "message" => %{
            "type" => "string",
            "maxLength" => 1200,
            "description" => "The message for the agent."
          },
          "attachments" => %{
            "type" => "array",
            "maxItems" => LoopyardRunner.Enclosures.most(),
            "items" => %{"type" => "string"},
            "description" =>
              "Absolute paths of files to send with it, up to 30 MB each and 60 MB in all: " <>
                "from your working folder, the folder of files the person sent you, or " <>
                "attach_file's staging folder. Copy anything else into the staging folder first."
          }
        },
        "required" => ["recipient", "message"]
      }
    },
    %{
      "name" => "list_ports",
      "description" =>
        @intro <>
          "Lists the ports you have registered with open_port and their Loopyard addresses.",
      "inputSchema" => %{"type" => "object", "properties" => %{}}
    },
    %{
      "name" => "attach_file",
      "description" =>
        "Attach a finished file directly to this chat. Call without arguments for a private staging directory, save the file there, then call with just its name. Up to 30 MB. Only attach files meant for the reader.",
      "inputSchema" => %{"type" => "object", "properties" => %{"name" => %{"type" => "string"}}}
    }
  ]

  @doc "The tools, as `tools/list` gives them."
  def tools, do: @tools

  @doc """
  Run on stdio until it closes. `args`: `--home DIR --agent PROC`, and
  `--ready FILE` for a file made once the tools have been listed
  (`LoopyardRunner.Acp.Antigravity.Launch`).
  """
  def main(args) do
    parsed = OptionParser.parse(args, strict: [home: :string, agent: :string, ready: :string])

    case with({opts, [], []} <- parsed, do: Map.new(opts)) do
      %{home: home, agent: agent} = opts ->
        socket = LoopyardRunner.Ports.socket(Path.expand(home))
        # Lifetime only. No proposals, secrets or periodic requests pass here.
        monitor = Connection.monitor(socket, agent)

        try do
          # One private directory per MCP process. Never resolve arbitrary
          # tool-supplied paths against the runner's working directory.
          outbox = LoopyardRunner.Outbox.new()

          loop(
            fn
              {{:attach, name}, proc} ->
                case outbox do
                  {:ok, dir} -> LoopyardRunner.Outbox.attach(dir, name, &ask(socket, {&1, proc}))
                  _ -> {:error, "Could not prepare a folder for attachments."}
                end

              # Read here, as this agent's own helper, and sent up as bytes.
              {{:enclose, request, paths}, proc} ->
                roots = LoopyardRunner.Enclosures.roots(home, proc, outbox)

                with {:ok, files} <- LoopyardRunner.Enclosures.read(paths, roots),
                     do: ask(socket, {{:propose, Map.put(request, "attachments", files)}, proc})

              other ->
                ask(socket, other)
            end,
            agent,
            opts[:ready]
          )
        after
          send(monitor, :stop)
        end

      _ ->
        IO.puts(:stderr, "Usage: loopyard runner mcp --home DIR --agent PROC")
        {:error, :usage}
    end
  end

  @doc false
  defdelegate watch(socket, agent), to: Connection

  # Retire completed workers between reads, including in very long sessions.
  defp reap(waiting) do
    receive do
      {:DOWN, ref, :process, _, _} when is_map_key(waiting, ref) -> reap(Map.delete(waiting, ref))
    after
      0 -> waiting
    end
  end

  defp loop(ask, agent, ready, waiting \\ %{}) do
    waiting = reap(waiting)
    # The packed CLI uses Unicode stdio. Binary reads request Latin-1 and
    # can end the transport on a single non-Latin character in a tool call.
    case IO.read(:stdio, :line) do
      line when is_binary(line) ->
        case decode(line) do
          # A proposal waits for the person: in a process of its own, so
          # nothing else waits behind it. One write is one line, whole.
          {:ok, %{"method" => "tools/call", "params" => %{"name" => name}} = message}
          when name in [
                 "do_action",
                 "confirm",
                 "health",
                 "list_actions",
                 "list_agents",
                 "send_message"
               ] ->
            {pid, ref} = spawn_monitor(fn -> reply(message, ask, agent) end)
            loop(ask, agent, ready, Map.put(waiting, ref, pid))

          {:ok, %{"method" => "tools/list"} = message} when is_binary(ready) ->
            reply(message, ask, agent)
            File.touch(ready)
            loop(ask, agent, nil, waiting)

          {:ok, message} ->
            reply(message, ask, agent)
            loop(ask, agent, ready, waiting)

          _ ->
            loop(ask, agent, ready, waiting)
        end

      _eof ->
        # What is still waiting is answered before this ends.
        for {ref, pid} <- waiting do
          receive do
            {:DOWN, ^ref, :process, ^pid, _} -> :ok
          end
        end

        :ok
    end
  end

  defp reply(message, ask, agent) do
    with reply when reply != nil <- handle(message, &ask.({&1, agent})) do
      IO.write(:stdio, JSON.encode!(reply) <> "\n")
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
  given `{:open, port, name}`, `{:close, port}`, `{:list}`,
  `{:attach, name}`, `{:enclose, request, paths}` (a message with files
  to read first) or `{:propose, request}` and answers
  `{:ok, text}` or `{:error, text}`.
  """
  def handle(%{"id" => id, "method" => method} = message, ask) do
    case answer(method, message["params"] || %{}, ask) do
      {:error, code, text} ->
        %{"jsonrpc" => "2.0", "id" => id, "error" => %{"code" => code, "message" => text}}

      result ->
        %{"jsonrpc" => "2.0", "id" => id, "result" => result}
    end
  rescue
    # A malformed call must not bring down the shared stdio transport.
    _ ->
      %{
        "jsonrpc" => "2.0",
        "id" => id,
        "error" => %{"code" => -32603, "message" => "Loopyard could not handle the request."}
      }
  end

  def handle(_notification, _ask), do: nil

  defp answer("initialize", params, _ask) do
    %{
      "protocolVersion" => params["protocolVersion"] || "2025-06-18",
      "capabilities" => %{"tools" => %{}},
      "serverInfo" => %{"name" => "loopyard", "version" => @version},
      "instructions" =>
        "You are running under Loopyard. When you start a dev server or anything else that " <>
          "listens on a port, register it with open_port so the person can open it from Loopyard. " <>
          "Change this agent in Loopyard only with do_action, and ask with confirm before " <>
          "anything that reaches other people or cannot be undone. Before something heavy, " <>
          "health says how the machines and accounts you share are doing."
    }
  end

  defp answer("ping", _params, _ask), do: %{}
  defp answer("tools/list", _params, _ask), do: %{"tools" => @tools}

  defp answer("tools/call", %{"name" => name} = params, ask) do
    args = params["arguments"] || %{}

    reply =
      case {name, args["port"]} do
        {"attach_file", _} ->
          ask.({:attach, args["name"]})

        {"list_ports", _} ->
          ask.({:list})

        {"health", _} ->
          with(
            {:ok, text} <- ask.({:propose, %{"kind" => "health"}}),
            do: {:ok, text <> LoopyardRunner.MCP.Footprint.read()}
          )

        {"list_agents", _} ->
          ask.({:propose, %{"kind" => "agents"}})

        {"send_message", _} ->
          request = %{
            "kind" => "message",
            "recipient" => args["recipient"],
            "message" => args["message"]
          }

          case args["attachments"] do
            empty when empty in [nil, []] -> ask.({:propose, request})
            paths when is_list(paths) -> ask.({:enclose, request, paths})
            _ -> {:error, "attachments is a list of absolute file paths."}
          end

        {"list_actions", _} ->
          ask.({:propose, %{"kind" => "list"}})

        {"do_action", _} ->
          ask.({:propose, action(args)})

        {"confirm", _} ->
          ask.({:propose, confirm(args)})

        {_, port} when not is_integer(port) or port < 1 or port > 65_535 ->
          port_error()

        {"open_port", port} ->
          ask.({:open, port, name(args["name"])})

        {"close_port", port} ->
          ask.({:close, port})

        _ ->
          {:error, "There is no tool called #{name}."}
      end

    {error?, text} =
      case reply do
        {:ok, text} -> {false, text}
        {:error, text} -> {true, text}
      end

    %{"content" => [%{"type" => "text", "text" => text}], "isError" => error?}
  end

  defp answer(method, _params, _ask), do: {:error, -32_601, "Method not found: #{method}"}

  defp action(args) do
    %{
      "kind" => "do",
      "action" => text(args["action"], 40),
      "value" => text(args["value"], 200),
      "why" => text(args["why"], 300)
    }
  end

  defp confirm(args) do
    %{
      "kind" => "confirm",
      "what" => text(args["what"], 200),
      "why" => text(args["why"], 300),
      "routine" => args["routine"] == true
    }
  end

  defp text(value, max) when is_binary(value), do: String.slice(value, 0, max)
  defp text(_value, _max), do: nil

  defp port_error, do: {:error, "port must be a whole number from 1 to 65535."}

  defp name(name) when is_binary(name), do: name
  defp name(_), do: nil

  # One request to the runner, on a connection of its own.
  defp ask(socket, {request, agent}) do
    term =
      case request do
        {:open, port, name} ->
          {:open, agent, port, name}

        {:close, port} ->
          {:close, agent, port}

        {:list} ->
          {:list, agent}

        {:propose, %{"kind" => kind} = request} when kind in ["do", "confirm", "message"] ->
          # Timestamp once, before a disconnected runner can buffer or replay it.
          if System.get_env("LOOPYARD_TIMED_APPROVALS") == "1" do
            {:propose, agent,
             Map.put(request, "approval_started_at", System.system_time(:millisecond))}
          else
            {:propose, agent, request}
          end

        {:propose, request} ->
          {:propose, agent, request}
      end

    Connection.request(socket, term)
  end
end
