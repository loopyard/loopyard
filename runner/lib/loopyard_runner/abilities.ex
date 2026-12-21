defmodule LoopyardRunner.Abilities do
  @moduledoc """
  What this machine offers a person through the server, by service name:
  `"shell"` (a login shell, `LoopyardRunner.Shell`) and, named for the
  next step, `"screen"` (`LoopyardRunner.Screen`).

  It is composed, not switched on: each service is an ability (a
  behaviour), each way of doing one is a module, and each operating
  system's profile (`LoopyardRunner.Systems`) lists the ways it has. What
  the machine says it offers (its "services" fact, `offered/0`) is derived
  from that, from what the way finds on this machine (`available?/0`: the
  pty helper is there), and from what the machine was started without:

    * `"available"`: it opens one when the server asks;
    * `"refused"`: started with `--no-shell` or `--no-screen` on this
      machine. The runner itself refuses that stream, whatever the server
      says; only running the command again here without it changes that;
    * `"unsupported"`: this system has no way of doing it (yet).

  (`"off"`, for a screen with nothing to share, comes with the screen.)
  The server and its pages only read these words. A runner from before
  them says nothing, and the server counts that as allowing: the stream
  it opens is then refused as not understood until the runner is updated.

  Streams for a service are `{:service, name, id, params}`
  (`LoopyardRunner.Link.Handler.handle_stream/2`): `accept/3` hands one to
  the ability, or refuses it `:refused` or `:unsupported`.
  """

  @services %{"shell" => LoopyardRunner.Shell, "screen" => LoopyardRunner.Screen}

  @doc "The services there are, by name."
  def names, do: @services |> Map.keys() |> Enum.sort()

  @doc "The service names this machine was started without (`--no-shell`, `--no-screen`)."
  def refused, do: Application.get_env(:loopyard_runner, :refused, [])

  @doc "What each service is here, in the words above."
  def offered do
    ways = LoopyardRunner.Systems.current().abilities()
    Map.new(names(), &{&1, status(&1, ways[&1])})
  end

  defp status(name, way) do
    cond do
      name in refused() -> "refused"
      way != nil and way.available?() -> "available"
      true -> "unsupported"
    end
  end

  @doc """
  A stream the server opened for service `name`: what Tether is to
  answer. Accepted only for a service this machine offers now.
  """
  def accept(name, id, params) do
    case offered()[name] do
      "available" ->
        way = LoopyardRunner.Systems.current().abilities()[name]
        @services[name].accept(way, id, params)

      "refused" ->
        {:refuse, :refused}

      _ ->
        {:refuse, :unsupported}
    end
  end

  @doc "A control message for an open service (`{:resize, id, rows, cols}`)."
  def control({:resize, id, rows, cols}), do: LoopyardRunner.Shell.resize(id, rows, cols)
end
