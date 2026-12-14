defmodule Loopyard.Wire.Contract do
  @moduledoc """
  `Loopyard.Wire` as a Hermetic contract: the same messages, term for term,
  for a runner linked over Hermetic rather than a WebSocket.

  The runner dials, so it is the client; the mothership is the server. A
  message is the `Loopyard.Wire` term itself, so what acts on one doesn't
  know which link it came over.

  Every field is bounded. A file goes in one message, up to 40 MB, as over
  the WebSocket; the link it runs on now (a Unix socket on one machine)
  carries that in moments.
  """
  use Hermetic.Contract

  @proc {:string, max: 256}
  @ref {:string, max: 256}
  @text {:string, max: 65_536}
  @path {:string, max: 4_096}
  # Lines in and out are a process's own: a line of stream-json can hold a
  # picture, and a message in can carry attached files inline, so they are
  # allowed what a WebSocket frame is (96 MB), as over the WebSocket. Both
  # sides' `max_frame:` leave room for the envelope.
  @line {:binary, max: 96_000_000}
  @port {:integer, min: 0, max: 65_535}
  @conn :integer

  # `run`: one start of a runner, made up when it starts. `rejoin`: a runner
  # coming back after another took its place, which only an empty seat, or
  # one its own run holds, lets in.
  hello(
    [
      machine: {:string, max: 256},
      run: {:optional, {:string, max: 64}},
      rejoin: {:optional, :boolean}
    ],
    from: :client
  )

  # --- mothership to runner ---

  cast(
    :start,
    [
      proc: @proc,
      spec:
        {:map,
         [
           cmd: @path,
           args: {:list, @text, max: 10_000},
           cwd: @path,
           env: {:map_of, {:string, max: 1_024}, {:string, max: 1_048_576}, max: 10_000}
         ]}
    ],
    from: :server
  )

  cast(:input, [proc: @proc, n: {:integer, min: 1}, data: @line], from: :server)
  cast(:stop, [proc: @proc], from: :server)
  cast(:ack, [proc: @proc, seq: :integer], from: :server)
  cast(:resume, [proc: @proc, seq: :integer], from: :server)
  cast(:peek, [proc: @proc, ref: @ref, path: {:string, max: 1_024}], from: :server)
  cast(:unwelcome, [wire: :integer], from: :server)
  cast(:port_ready, [proc: @proc, port: @port, urls: {:list, @path, max: 64}], from: :server)
  cast(:port_refused, [proc: @proc, port: @port, reason: @text], from: :server)
  cast(:tcp_open, [conn: @conn, proc: @proc, port: @port], from: :server)
  cast(:files, [owner: @ref], from: :server)

  cast(:file, [owner: @ref, name: @path, bytes: {:binary, max: 41_943_040}], from: :server)

  cast(:unfile, [owner: @ref, name: {:optional, @path}], from: :server)

  cast(
    :proposed,
    [proc: @proc, ref: @ref, reply: {:tuple, [{:one_of, [:ok, :error]}, @text]}],
    from: :server
  )

  # --- runner to mothership ---

  cast(
    :hello,
    [
      machine: {:string, max: 256},
      wire: :integer,
      procs: {:list, {:tuple, [@proc, :integer, :integer]}, max: 10_000},
      facts: :plain
    ],
    from: :client
  )

  cast(:started, [proc: @proc, os_pid: :integer], from: :client)
  cast(:start_failed, [proc: @proc, reason: @text], from: :client)
  cast(:output, [proc: @proc, seq: :integer, line: @line], from: :client)
  cast(:taken, [proc: @proc, n: {:integer, min: 0}], from: :client)
  cast(:exited, [proc: @proc, seq: :integer, status: :integer, tail: @text], from: :client)
  cast(:gone, [proc: @proc], from: :client)

  cast(:peeked, [proc: @proc, ref: @ref, tail: {:optional, {:string, max: 1_048_576}}],
    from: :client
  )

  cast(:vitals, [report: :plain], from: :client)
  cast(:ports, [rows: {:list, {:tuple, [@proc, @port, :plain]}, max: 10_000}], from: :client)
  cast(:port_opened, [proc: @proc, port: @port, info: :plain], from: :client)
  cast(:port_closed, [proc: @proc, port: @port], from: :client)
  cast(:propose, [proc: @proc, ref: @ref, request: :plain], from: :client)

  # --- both ways, for a connection carried over the link ---

  cast(:tcp_data, [conn: @conn, bytes: {:binary, max: 1_048_576}], from: :either)
  cast(:tcp_ack, [conn: @conn], from: :either)
  cast(:tcp_close, [conn: @conn], from: :either)

  @doc """
  The routes for `side`'s router: every message the other side sends goes
  to `fun`, rebuilt as its `Loopyard.Wire` term. Used by both routers so
  neither can miss one.
  """
  defmacro routes(side, fun) do
    other = if side == :server, do: :client, else: :server

    for {name, %{from: from, fields: fields}} <- __MODULE__.__hermetic__(:messages),
        from in [other, :either] do
      args = Macro.generate_arguments(length(fields), __MODULE__)

      quote do
        require Hermetic.Router
        Hermetic.Router.cast(unquote(name), __MODULE__, unquote(name), peer: true)

        @doc false
        def unquote(name)(unquote_splicing(args), peer),
          do: unquote(fun).({unquote(name), unquote_splicing(args)}, peer)
      end
    end
  end
end
