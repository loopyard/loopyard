defmodule LoopyardRunner.Link.Handler do
  @moduledoc """
  Every message a mothership sends over Tether, checked against its shape
  (`Loopyard.Wire.Shapes`) and handed to `LoopyardRunner.Link` as its
  `Loopyard.Wire` term. A message no clause matches is not understood, and
  Tether drops it; one whose strings or items are not what they should be
  is dropped here.
  """
  @behaviour Tether.Handler

  import Loopyard.Wire.Shapes

  alias LoopyardRunner.Link

  @impl true
  def handle_cast({:start, proc, %{cmd: cmd, args: args, cwd: cwd, env: env} = spec} = m, peer)
      when proc(proc) and map_size(spec) == 4 and path(cmd) and list(args, 10_000) and
             path(cwd) and is_map(env),
      do: take(m, peer, utf8?([proc, cmd, cwd]) and strings?(args, 65_536) and env?(env))

  def handle_cast({:input, proc, n, data} = m, peer) when proc(proc) and int(n, 1) and line(data),
    do: take(m, peer, utf8?([proc]))

  def handle_cast({:stop, proc} = m, peer) when proc(proc), do: take(m, peer, utf8?([proc]))

  def handle_cast({:ack, proc, seq} = m, peer) when proc(proc) and int(seq),
    do: take(m, peer, utf8?([proc]))

  def handle_cast({:resume, proc, seq} = m, peer) when proc(proc) and int(seq),
    do: take(m, peer, utf8?([proc]))

  def handle_cast({:peek, proc, ref, path} = m, peer)
      when proc(proc) and ref(ref) and bytes(path, 1_024),
      do: take(m, peer, utf8?([proc, ref, path]))

  def handle_cast({:unwelcome, wire} = m, peer) when int(wire), do: take(m, peer, true)

  def handle_cast({:port_ready, proc, port, urls} = m, peer)
      when proc(proc) and port(port) and list(urls, 64),
      do: take(m, peer, utf8?([proc]) and strings?(urls, 4_096))

  def handle_cast({:port_refused, proc, port, reason} = m, peer)
      when proc(proc) and port(port) and text(reason),
      do: take(m, peer, utf8?([proc, reason]))

  def handle_cast({:tcp_open, conn, proc, port} = m, peer)
      when conn(conn) and proc(proc) and port(port),
      do: take(m, peer, utf8?([proc]))

  def handle_cast({:files, owner} = m, peer) when ref(owner), do: take(m, peer, utf8?([owner]))

  def handle_cast({:file, owner, name, bytes} = m, peer)
      when ref(owner) and path(name) and bytes(bytes, 41_943_040),
      do: take(m, peer, utf8?([owner, name]))

  def handle_cast({:unfile, owner, nil} = m, peer) when ref(owner),
    do: take(m, peer, utf8?([owner]))

  def handle_cast({:unfile, owner, name} = m, peer) when ref(owner) and path(name),
    do: take(m, peer, utf8?([owner, name]))

  def handle_cast({:proposed, proc, ref, {kind, text}} = m, peer)
      when proc(proc) and ref(ref) and kind in [:ok, :error] and text(text),
      do: take(m, peer, utf8?([proc, ref, text]))

  def handle_cast({:refused, :needs_remote_access} = m, peer), do: take(m, peer, true)

  def handle_cast({:removed, server} = m, peer) when text(server),
    do: take(m, peer, utf8?([server]))

  def handle_cast({:set_login, on} = m, peer) when is_boolean(on), do: take(m, peer, true)

  def handle_cast({:run_build, build, sha, size, how} = m, peer)
      when bytes(build, 128) and bytes(sha, 64) and int(size, 1) and how in [:idle, :now, :retry],
      do: take(m, peer, utf8?([build]) and LoopyardRunner.Upgrade.sha?(sha))

  def handle_cast({:build_good, build} = m, peer) when bytes(build, 128),
    do: take(m, peer, utf8?([build]))

  def handle_cast({:relay_at, nil} = m, peer), do: take(m, peer, true)

  def handle_cast({:relay_at, address} = m, peer) when bytes(address, 300),
    do: take(m, peer, utf8?([address]) and match?({:ok, _}, LoopyardRunner.CLI.address(address)))

  def handle_cast({:tcp_data, conn, bytes} = m, peer) when conn(conn) and bytes(bytes, 1_048_576),
    do: take(m, peer, true)

  def handle_cast({:tcp_ack, conn} = m, peer) when conn(conn), do: take(m, peer, true)
  def handle_cast({:tcp_close, conn} = m, peer) when conn(conn), do: take(m, peer, true)

  defp take(message, peer, true), do: Link.arrived(message, peer)
  defp take(_message, _peer, false), do: :dropped
end
