defmodule LoopyardRunner.Abilities do
  @moduledoc """
  What this machine offers a person through the server, by service name:
  `"shell"` (a login shell, `LoopyardRunner.Shell`), `"screen"` (its
  screen, a named machine port: `LoopyardRunner.MachinePort`) and
  `"screen-viewer"` (another machine's screen shown here, in this
  system's own viewer: `LoopyardRunner.ScreenViewer`) and `"awake"`
  (this machine kept from sleeping while its runner runs:
  `LoopyardRunner.Awake`) and `"pack"` (a folder packed into a stream,
  or a stream unpacked into a folder, which is how an agent's work is
  carried to another machine: `LoopyardRunner.Pack`).

  It is composed, not switched on: each operating system's profile
  (`LoopyardRunner.Systems`) lists the ways it has, by name. A way is a
  module (`LoopyardRunner.Shell.Pty`), a named port of the machine,
  `{:port, n}` (macOS: `"screen" => {:port, 5900}`), carried as an agent's
  port is (another named port is one line in a profile), or a viewer,
  `{:viewer, opener}` (`LoopyardRunner.Opener`). What the machine
  says it offers (its "services" fact, `offered/0`) is derived from that,
  from what the way finds on this machine, and from what the machine was
  started without:

    * `"available"`: it opens one when the server asks;
    * `"listed"`: the same, for `"pack"`, which says how it packs
      (`LoopyardRunner.Pack.Format`). A server and a runner that do not pack
      alike each take the other as needing its update, so no move is begun
      between them;
    * `"off"`: a named port nothing listens on now (Screen Sharing turned
      off in System Settings). A stream is still taken to it, which looks
      again and refuses `:off` if it still is;
    * `"refused"`: started with `--no-shell`, `--no-screen` or
      `--no-awake` on this machine. The runner itself refuses that stream, whatever the server
      says; only running the command again here without it changes that;
    * `"unsupported"`: this system has no way of doing it (yet).

  The server and its pages only read these words. A runner from before
  them says nothing, and the server counts that as allowing: the stream
  it opens is then refused as not understood until the runner is updated.

  Streams for a service are `{:service, name, id, params}`
  (`LoopyardRunner.Link.Handler.handle_stream/2`): `accept/3` hands one to
  its way, or refuses it `:refused` or `:unsupported`.
  """

  alias LoopyardRunner.{MachinePort, ScreenViewer, Shell}

  # Every machine says these, offered or not.
  @named ["awake", "pack", "screen", "screen-viewer", "shell"]

  @doc "The services there are, by name: the named ones and any its profile adds."
  def names, do: Enum.sort(Enum.uniq(@named ++ Map.keys(ways())))

  defp ways, do: LoopyardRunner.Systems.current().abilities()

  @doc "The service names this machine was started without (`--no-shell`, `--no-screen`, `--no-awake`)."
  def refused, do: Application.get_env(:loopyard_runner, :refused, [])

  @doc "What each service is here, in the words above."
  def offered do
    ways = ways()
    Map.new(names(), &{&1, status(&1, ways[&1])})
  end

  defp status(name, way) do
    cond do
      name in refused() ->
        "refused"

      match?({:port, _}, way) ->
        MachinePort.state(name, elem(way, 1))

      match?({:pack, _}, way) ->
        if elem(way, 1).available?(), do: "listed", else: "unsupported"

      match?({:viewer, _}, way) or match?({:hold, _}, way) ->
        if elem(way, 1).available?(), do: "available", else: "unsupported"

      way != nil and way.available?() ->
        "available"

      true ->
        "unsupported"
    end
  end

  @doc """
  A stream the server opened for service `name`: what Tether is to
  answer. Accepted only for a service this machine offers now.
  """
  def accept(name, id, params, link \\ LoopyardRunner.Link) do
    case offered()[name] do
      said when said in ["available", "listed", "off"] ->
        case ways()[name] do
          # Held while the runner runs, not opened.
          {:hold, _} -> {:refuse, :unsupported}
          {:pack, _} -> LoopyardRunner.Pack.accept(id, params, link)
          {:port, port} -> MachinePort.accept(name, port, id, params)
          {:viewer, opener} -> ScreenViewer.accept(opener, id, params)
          way -> Shell.accept(way, id, params)
        end

      "refused" ->
        {:refuse, :refused}

      _ ->
        {:refuse, :unsupported}
    end
  end

  @doc "A control message for an open service (`{:resize, id, rows, cols}`)."
  def control({:resize, id, rows, cols}), do: Shell.resize(id, rows, cols)
end
