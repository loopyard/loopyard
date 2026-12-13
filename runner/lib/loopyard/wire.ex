defmodule Loopyard.Wire do
  @moduledoc """
  Everything a mothership and a runner say to each other.

  Messages are plain Elixir terms, one per WebSocket frame, serialized with
  Erlang's external term format. The runner on Loopyard's own machine
  carries the same terms over a Unix socket with Hermetic instead
  (`Loopyard.Wire.Contract`, which describes each of them). This module is the whole vocabulary: a term
  that is not listed here is refused on decode, so neither side can be made to
  act on a shape it does not know.

  Mothership to runner:

    * `{:start, proc, spec}` — run `spec.cmd` with `spec.args` in `spec.cwd`
      with `spec.env` (on top of a clean base environment)
    * `{:input, proc, n, data}` — line `n` for the process's stdin. The
      mothership numbers them from 1 and may send one more than once; the
      runner writes each number once, in order
    * `{:stop, proc}` — end the process and everything it started
    * `{:ack, proc, seq}` — output up to `seq` is stored; the runner may drop it
    * `{:resume, proc, seq}` — send again everything after `seq`
    * `{:peek, proc, ref, path}` — the end of the file a background command
      of that process writes its output to. The runner decides whether it is
      such a file (`LoopyardRunner.Peek`); `ref` comes back with the answer
    * `{:unwelcome, wire}` — said instead of anything else to a runner whose
      `hello` named another vocabulary version than the mothership's `wire`,
      just before the link is closed. Adding it changed nothing for a runner
      that is welcome, so the version did not move
    * `{:port_ready, proc, port, urls}` — Loopyard serves the port that
      process registered at these addresses
    * `{:port_refused, proc, port, reason}` — and this one it will not serve
    * `{:tcp_open, conn, proc, port}` — someone connected to Loopyard's port
      for that process's `port`: connect to it on this machine's loopback
      and carry the bytes as `conn`. The runner does so only for a port that
      process registered

    * `{:files, owner}` — make the folder this machine keeps `owner`'s
      attached files in (`LoopyardRunner.Files`), so a program can be
      pointed at it before it holds anything
    * `{:file, owner, name, bytes}` — keep a file a person attached under
      that name in that folder. May be said more than once
    * `{:unfile, owner, name}` — remove it; with `nil` for the name, all of
      that owner's files
    * `{:proposed, proc, ref, {:ok | :error, text}}` — the answer to that
      process's `propose`: words for the Claude that asked

  Runner to mothership:

    * `{:hello, machine, wire, procs, facts}` — which machine this is, the
      vocabulary version it speaks, what it is running (`{proc, seq, os_pid}`
      per process) and what is installed (a map with string keys). Among
      the facts, "roots" lists the folders it may start processes in; a
      runner from before that was added leaves it out
    * `{:started, proc, os_pid}` / `{:start_failed, proc, reason}`
    * `{:output, proc, seq, line}` — one line the process printed, untouched
    * `{:taken, proc, n}` — input up to line `n` has been written to the
      process; the mothership may stop keeping it
    * `{:exited, proc, seq, status, stderr_tail}` — the process ended; numbered
      in the same sequence as its output so it replays like a line
    * `{:gone, proc}` — the runner has no such process
    * `{:peeked, proc, ref, tail}` — the answer to `peek`: the file's last
      part as text, or nil if it may not or cannot be read
    * `{:vitals, report}` — a short health report (a map with string keys)
    * `{:ports, rows}` — every port its processes have registered
      (`{proc, port, info}` each), said once after `hello`
    * `{:port_opened, proc, port, info}` / `{:port_closed, proc, port}` — a
      process registered a port it serves, or no longer does. `info` is a
      plain map: "name", and "pid" and "command" of what listens there
    * `{:propose, proc, ref, request}` — that process's Claude asks through
      its Loopyard tools for something only the person may allow, or wants
      to know what it may ask for (`Loopyard.Actions`). `request` is a plain
      map. Said again after every `hello` until it is answered, so the same
      `ref` may come more than once

  Both ways, for a connection carried over the link (`LoopyardRunner.Tunnel`):

    * `{:tcp_data, conn, bytes}` — bytes that arrived on one end
    * `{:tcp_ack, conn}` — one `tcp_data` was written out at this end; the
      other end reads ahead only a few unacknowledged pieces
    * `{:tcp_close, conn}` — this end closed, or could not connect

  The port and connection messages were added without moving the version:
  a runner from before them never sends them and drops them unread (they are
  not in its vocabulary), so it keeps working and its processes simply have
  no ports.

  The file messages were added the same way, and so were `propose` and
  `proposed`. A runner that keeps files says
  where in its facts ("files"), and the mothership sends none to a runner
  that does not.

  `proc` is an id the mothership chooses. The runner never looks inside
  `data` or `line`.
  """

  @version 3

  @type proc :: String.t()
  @type spec :: %{
          cmd: String.t(),
          args: [String.t()],
          cwd: String.t(),
          env: %{String.t() => String.t()}
        }

  @doc "The vocabulary version; a runner reports it in `hello`."
  def version, do: @version

  @doc "Serialize a message."
  @spec encode(term()) :: binary()
  def encode(term), do: :erlang.term_to_binary(term)

  @doc "Decode a frame a RUNNER sent. Unknown shapes are `:error`."
  @spec decode_from_runner(binary()) :: {:ok, term()} | :error
  def decode_from_runner(bin), do: decode(bin, &from_runner?/1)

  @doc "Decode a frame the MOTHERSHIP sent. Unknown shapes are `:error`."
  @spec decode_from_mothership(binary()) :: {:ok, term()} | :error
  def decode_from_mothership(bin), do: decode(bin, &from_mothership?/1)

  defp decode(bin, valid?) when is_binary(bin) do
    term = :erlang.binary_to_term(bin, [:safe])
    if valid?.(term), do: {:ok, term}, else: :error
  rescue
    ArgumentError -> :error
  end

  defp decode(_bin, _valid?), do: :error

  @doc false
  def from_mothership?({:start, proc, %{cmd: cmd, args: args, cwd: cwd, env: env}})
      when is_binary(proc) and is_binary(cmd) and is_list(args) and is_binary(cwd) and is_map(env),
      do:
        Enum.all?(args, &is_binary/1) and
          Enum.all?(env, fn {k, v} -> is_binary(k) and is_binary(v) end)

  def from_mothership?({:input, proc, n, data})
      when is_binary(proc) and is_integer(n) and n > 0 and is_binary(data),
      do: true

  def from_mothership?({:stop, proc}) when is_binary(proc), do: true
  def from_mothership?({:ack, proc, seq}) when is_binary(proc) and is_integer(seq), do: true
  def from_mothership?({:resume, proc, seq}) when is_binary(proc) and is_integer(seq), do: true

  def from_mothership?({:peek, proc, ref, path})
      when is_binary(proc) and is_binary(ref) and is_binary(path) and byte_size(path) <= 1024,
      do: true

  def from_mothership?({:unwelcome, wire}) when is_integer(wire), do: true

  def from_mothership?({:port_ready, proc, port, urls})
      when is_binary(proc) and is_integer(port) and is_list(urls),
      do: Enum.all?(urls, &is_binary/1)

  def from_mothership?({:port_refused, proc, port, reason})
      when is_binary(proc) and is_integer(port) and is_binary(reason),
      do: true

  def from_mothership?({:tcp_open, conn, proc, port})
      when is_integer(conn) and is_binary(proc) and is_integer(port),
      do: true

  def from_mothership?({:files, owner}) when is_binary(owner), do: true

  def from_mothership?({:file, owner, name, bytes})
      when is_binary(owner) and is_binary(name) and is_binary(bytes) and
             byte_size(bytes) <= 41_943_040,
      do: true

  def from_mothership?({:unfile, owner, name})
      when is_binary(owner) and (is_binary(name) or is_nil(name)),
      do: true

  def from_mothership?({:proposed, proc, ref, {kind, text}})
      when is_binary(proc) and is_binary(ref) and kind in [:ok, :error] and is_binary(text),
      do: true

  def from_mothership?(term), do: tunnel?(term)

  @doc false
  def from_runner?({:hello, machine, wire, procs, facts})
      when is_binary(machine) and is_integer(wire) and is_list(procs) and is_map(facts),
      do: Enum.all?(procs, &proc_row?/1) and plain?(facts)

  def from_runner?({:started, proc, os_pid}) when is_binary(proc) and is_integer(os_pid), do: true

  def from_runner?({:start_failed, proc, reason}) when is_binary(proc) and is_binary(reason),
    do: true

  def from_runner?({:output, proc, seq, line})
      when is_binary(proc) and is_integer(seq) and is_binary(line),
      do: true

  def from_runner?({:taken, proc, n}) when is_binary(proc) and is_integer(n) and n >= 0, do: true

  def from_runner?({:exited, proc, seq, status, tail})
      when is_binary(proc) and is_integer(seq) and is_integer(status) and is_binary(tail),
      do: true

  def from_runner?({:gone, proc}) when is_binary(proc), do: true

  def from_runner?({:peeked, proc, ref, tail})
      when is_binary(proc) and is_binary(ref) and (is_binary(tail) or is_nil(tail)),
      do: true

  def from_runner?({:vitals, report}) when is_map(report), do: plain?(report)

  def from_runner?({:ports, rows}) when is_list(rows),
    do: Enum.all?(rows, &port_row?/1)

  def from_runner?({:port_opened, proc, port, info}), do: port_row?({proc, port, info})

  def from_runner?({:port_closed, proc, port}) when is_binary(proc) and is_integer(port),
    do: true

  def from_runner?({:propose, proc, ref, request})
      when is_binary(proc) and is_binary(ref) and is_map(request),
      do: plain?(request)

  def from_runner?(term), do: tunnel?(term)

  # A connection carried over the link, the same both ways. A piece is at most
  # what one end reads at a time, with room to spare.
  defp tunnel?({:tcp_data, conn, data})
       when is_integer(conn) and is_binary(data) and byte_size(data) <= 1_048_576,
       do: true

  defp tunnel?({:tcp_ack, conn}) when is_integer(conn), do: true
  defp tunnel?({:tcp_close, conn}) when is_integer(conn), do: true
  defp tunnel?(_), do: false

  defp port_row?({proc, port, info}) when is_binary(proc) and is_integer(port) and is_map(info),
    do: plain?(info)

  defp port_row?(_), do: false

  defp proc_row?({proc, seq, os_pid})
       when is_binary(proc) and is_integer(seq) and is_integer(os_pid),
       do: true

  defp proc_row?(_), do: false

  # Facts and vitals are free-form but must be plain data with string keys: no
  # pids, funs, references or ports can ride in from a runner, and no atoms
  # beyond true/false/nil (decoding is `:safe`, so an unknown atom would refuse
  # the whole frame).
  defp plain?(term) when is_binary(term) or is_number(term) or is_boolean(term) or is_nil(term),
    do: true

  defp plain?(term) when is_list(term), do: Enum.all?(term, &plain?/1)

  defp plain?(term) when is_map(term),
    do: Enum.all?(term, fn {k, v} -> plain?(k) and plain?(v) end)

  defp plain?(_), do: false
end
