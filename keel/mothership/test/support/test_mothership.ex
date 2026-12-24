defmodule Keel.TestMothership do
  @moduledoc false
  # An example mothership, as a host builds one from `Keel.Mothership`: TLS
  # 1.3 with a key of its own, every kernel let in by its certificate (a
  # host would look it up), offering the bundle the test says, and telling
  # the test what each kernel says (through the book's `on_change`).

  @doc """
  Start one for `owner`: `%{listener:, port:, book:, identity:}`. `port:`
  to listen at a given one (a mothership started again). Every kernel's
  dial reaches its authenticate as `{:dialed, known?}` to `owner`; it lets
  in only while `known/1` says so (yes at start).
  """
  def start(owner, opts \\ []) do
    root = Tether.Authority.new("test mothership")
    id = Tether.Authority.issue(root, "test mothership", :server, days: :never)
    book = :"Keel.TestBook#{System.unique_integer([:positive])}"
    :persistent_term.put({__MODULE__, :offer}, nil)
    :persistent_term.put({__MODULE__, :known}, true)
    :persistent_term.put({__MODULE__, :healthy}, Keyword.get(opts, :healthy, false))

    {:ok, book_pid} =
      Keel.Mothership.Book.start_link(
        name: book,
        healthy?: fn _id, _hash -> :persistent_term.get({__MODULE__, :healthy}) end,
        on_change: fn id, kernel -> send(owner, {:kernel, id, kernel}) end
      )

    Process.unlink(book_pid)

    {:ok, listener} =
      Tether.Listener.start_link(
        Keel.Mothership.listener(
          [
            transport: :tls,
            ip: {127, 0, 0, 1},
            port: Keyword.get(opts, :port, 0),
            socket: [
              certs_keys: [%{cert: id.certificate, key: {:ECPrivateKey, id.key}}],
              verify: :verify_peer,
              fail_if_no_peer_cert: true,
              cacerts: [],
              verify_fun: {fn _, _, s -> {:valid, s} end, nil}
            ],
            anyone: true
          ],
          protocol: "keel.test",
          book: book,
          authenticate: fn _hello, %{certificate: c} ->
            known = :persistent_term.get({__MODULE__, :known})
            send(owner, {:dialed, known})
            if known, do: {:ok, :crypto.hash(:sha256, c)}, else: {:error, :unknown}
          end,
          offer: fn _peer -> offered() end,
          served?: fn _peer -> Keyword.get(opts, :served, true) end
        )
      )

    Process.unlink(listener)
    %{listener: listener, port: Tether.Listener.port(listener), book: book, book_pid: book_pid}
  end

  @doc "Stop it."
  def stop(m) do
    Process.exit(m.listener, :shutdown)
    Process.exit(m.book_pid, :shutdown)
  end

  @doc "Offer the stack of this layer, or of these files (or nil: keep)."
  def offer(nil), do: :persistent_term.put({__MODULE__, :offer}, nil)
  def offer(%{file: file}), do: :persistent_term.put({__MODULE__, :offer}, [file])
  def offer(files) when is_list(files), do: :persistent_term.put({__MODULE__, :offer}, files)

  @doc "Whether a kernel's key is let in (the host's authenticate)."
  def known(yes), do: :persistent_term.put({__MODULE__, :known}, yes)

  @doc "Whether a bundle on trial is good (the health rule)."
  def healthy(yes), do: :persistent_term.put({__MODULE__, :healthy}, yes)

  @doc "The bundle offered now, as `Keel.Bundle.read/1` gives it."
  def offered do
    case :persistent_term.get({__MODULE__, :offer}) do
      nil -> nil
      files -> Keel.Bundle.read(files)
    end
  end

  @doc "The Tether options a kernel dials this one with."
  def way(m) do
    root = Tether.Authority.new("test kernel")
    id = Tether.Authority.issue(root, "test kernel", :client, days: :never)

    [
      transport: :tls,
      host: "127.0.0.1",
      port: m.port,
      anyone: true,
      socket: [
        certs_keys: [%{cert: id.certificate, key: {:ECPrivateKey, id.key}}],
        verify: :verify_peer,
        cacerts: [],
        verify_fun: {fn _, _, s -> {:valid, s} end, nil},
        server_name_indication: :disable
      ],
      backoff_ms: {200, 1_000}
    ]
  end
end
