defmodule LoopyardRunner.Link.Handler do
  @moduledoc """
  Every message a mothership sends over Tether, checked against its shape
  (`Loopyard.Wire.Shapes`) and handed to `LoopyardRunner.Link` as its
  `Loopyard.Wire` term. A message no clause matches is not understood, and
  Tether drops it; one whose strings or items are not what they should be
  is dropped here. The streams a mothership opens, a forwarded port's
  connection and a service's (a shell, `LoopyardRunner.Abilities`), are
  taken by `handle_stream/2` the same way.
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

  def handle_cast({:bad_version, program, version, bad} = m, peer)
      when bytes(program, 256) and bytes(version, 256) and is_boolean(bad),
      do: take(m, peer, utf8?([program, version]))

  def handle_cast({:harness, versions} = m, peer)
      when is_map(versions) and map_size(versions) <= 32,
      do: take(m, peer, harness?(versions))

  def handle_cast({:sign_in, kind, account, auth} = m, peer)
      when bytes(kind, 32) and bytes(account, 64) and
             (auth in [nil, :forget] or bytes(auth, 65_536)),
      do: take(m, peer, utf8?([kind, account]) and (is_atom(auth) or String.valid?(auth)))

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

  def handle_cast({:set_awake, on} = m, peer) when is_boolean(on), do: take(m, peer, true)

  def handle_cast({:run_build, build, sha, size, how} = m, peer)
      when bytes(build, 128) and bytes(sha, 64) and int(size, 1) and how in [:idle, :now, :retry],
      do: take(m, peer, utf8?([build]) and LoopyardRunner.Upgrade.sha?(sha))

  def handle_cast({:restart, build, how} = m, peer)
      when bytes(build, 128) and how in [:idle, :now],
      do: take(m, peer, utf8?([build]))

  def handle_cast({:build_good, build} = m, peer) when bytes(build, 128),
    do: take(m, peer, utf8?([build]))

  def handle_cast({:pack, ref, op, params} = m, peer)
      when ref(ref) and bytes(op, 32) and is_map(params),
      do: take(m, peer, utf8?([ref, op]) and plain?(params))

  def handle_cast({:relay_at, nil} = m, peer), do: take(m, peer, true)

  # A hint like `relay_at`, so a short list of plain addresses, each read
  # as the command reads `--link`; anything else and the list is dropped.
  def handle_cast({:link_at, addresses} = m, peer) when list(addresses, 16),
    do:
      take(
        m,
        peer,
        strings?(addresses, 300) and
          Enum.all?(addresses, &match?({:ok, _}, LoopyardRunner.CLI.address(&1)))
      )

  def handle_cast({:relay_at, address} = m, peer) when bytes(address, 300),
    do: take(m, peer, utf8?([address]) and match?({:ok, _}, LoopyardRunner.CLI.address(address)))

  # A shell's terminal changed size (`LoopyardRunner.Shell`): straight
  # to the shell it names, which is this link's only if this link opened
  # it (an id is the server's, and only the server opens streams).
  def handle_cast({:resize, id, rows, cols}, _peer)
      when ref(id) and is_integer(rows) and rows in 1..1000 and is_integer(cols) and
             cols in 1..1000,
      do: LoopyardRunner.Abilities.control({:resize, id, rows, cols})

  # A connection someone made to Loopyard's port for that process's
  # `port`, as a stream: carried to the port on this machine's loopback
  # only, and only for a port that process registered
  # (`LoopyardRunner.Ports.carry/2`). No stream but these two is taken: no
  # clause, and Tether refuses it `:not_understood`.
  @impl true
  def handle_stream({:port, proc, port}, _peer) when proc(proc) and port(port) and port > 0 do
    if utf8?([proc]), do: LoopyardRunner.Ports.carry(proc, port), else: {:refuse, :not_open}
  end

  # A service this machine offers a person at the server: a shell or its
  # screen. Taken only for a service it offers now
  # (`LoopyardRunner.Abilities`): one it was started without is refused
  # `:refused` whatever the server says, one this system cannot do
  # `:unsupported`.
  def handle_stream({:service, name, id, params}, peer)
      when bytes(name, 32) and ref(id) and is_map(params) and map_size(params) <= 8 do
    if utf8?([name, id]),
      do: LoopyardRunner.Abilities.accept(name, id, params, peer.assigns[:link] || Link),
      else: {:refuse, :not_understood}
  end

  defp take(message, peer, true), do: Link.arrived(message, peer)
  defp take(_message, _peer, false), do: :dropped

  # The versions a mothership names: short names to versions.
  defp harness?(versions),
    do:
      Enum.all?(versions, fn
        {name, v}
        when is_binary(name) and byte_size(name) <= 64 and is_binary(v) and
               byte_size(v) <= 64 ->
          String.valid?(name) and String.valid?(v)

        _ ->
          false
      end)
end
